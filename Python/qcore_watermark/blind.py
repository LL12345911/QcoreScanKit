"""抗攻击盲水印（Haar DWT + 4×4 DCT + SVD 奇异值量化）—— QCBlindWatermark 的 Python 对齐实现。"""

from __future__ import annotations

import math
from dataclasses import dataclass, replace
from typing import Callable, Optional, Tuple, Union

import numpy as np
from PIL import Image

from . import _carrier, _numeric as _numeric_module, reed_solomon
from ._image import (
    create_gray_image,
    create_image,
    encode_image,
    load_gray_u8,
    load_image,
    resize_rgba_bilinear,
    save_image,
)
from ._numeric import (
    build_block_permutation,
    build_block_permutations,
    build_watermark_permutation,
    clamp_pixel_c,
    dct4_forward,
    dct4_inverse,
    demodulate_sigma,
    prepare_bit_mapping,
    quantize_sigma,
    singular_values4_batch,
    svd4_batch,
)
from .errors import (
    BLIND_ERROR_DOMAIN,
    ERR_CANCELLED,
    ERR_IMAGE_READ,
    ERR_IMAGE_TOO_SMALL,
    ERR_IMAGE_WRITE,
    ERR_INVALID_ARGUMENT,
    ERR_INVALID_PAYLOAD,
    ERR_NIL_IMAGE,
    ERR_NOT_DETECTED,
    BlindWatermarkOptions,
    BlindWatermarkRawResult,
    BlindWatermarkResult,
    QCWatermarkError,
)

# 常量（与 QCBlindWatermark.h / .m 一致）
BLIND_MAX_PAYLOAD_BYTES = 58
BLIND_LEGACY_MAX_PAYLOAD_BYTES = 26
BLIND_DEFAULT_CARRIER_SIZE = 600
BLIND_BLOCK_SIZE = 4
BLIND_LEGACY_FRAME_BITS = 256
BLIND_LEGACY_FRAME_BYTES = 32
BLIND_LEGACY_PAYLOAD_BYTES = 26
BLIND_FRAME_BITS = 512
BLIND_FRAME_BYTES = 64
BLIND_PAYLOAD_BYTES = 58
BLIND_HEADER_BYTES = 4
BLIND_CHANNEL_COUNT = 3
BLIND_IMAGE_MAX_SIDE = 16384
BLIND_IMAGE_MAX_PIXELS = 200000000

# 帧级纠错（v3，frame_ecc 开启时使用）：512-bit 帧 = 48 字节数据 + 16 字节 RS 校验（纠正 ≤8 字节错）。
BLIND_ECC_VERSION = 3
BLIND_ECC_FRAME_BITS = 512
BLIND_ECC_FRAME_BYTES = 64
BLIND_ECC_PARITY_BYTES = 16
BLIND_ECC_DATA_BYTES = BLIND_ECC_FRAME_BYTES - BLIND_ECC_PARITY_BYTES
BLIND_ECC_MAX_PAYLOAD_BYTES = BLIND_ECC_DATA_BYTES - 4

MAGIC0 = 0x51
MAGIC1 = 0x57
VERSION_LEGACY = 1
VERSION = 2
VERSION_ECC = 3


def _error(code: int, message: str) -> QCWatermarkError:
    return QCWatermarkError(code, message, BLIND_ERROR_DOMAIN)


def _check_cancel(cancel: Optional[Callable[[], bool]]) -> None:
    """检查协作式取消回调；命中时抛出 ERR_CANCELLED，不改变任何像素结果。"""
    if cancel is None:
        return
    try:
        cancelled = bool(cancel())
    except Exception:  # noqa: BLE001
        cancelled = False
    if cancelled:
        raise _error(ERR_CANCELLED, "任务已取消")


def default_options() -> BlindWatermarkOptions:
    return BlindWatermarkOptions()


def _resolve_options(opts: Optional[BlindWatermarkOptions]) -> BlindWatermarkOptions:
    resolved = opts if opts is not None else default_options()
    if not math.isfinite(resolved.d1) or resolved.d1 < 8.0 or resolved.d1 > 128.0:
        raise _error(ERR_INVALID_ARGUMENT, "盲水印选项非法：d1 需在 8..128。")
    if not math.isfinite(resolved.d2) or resolved.d2 < 0.0 or resolved.d2 > 64.0:
        raise _error(ERR_INVALID_ARGUMENT, "盲水印选项非法：d2 需在 0..64。")
    return resolved


def _crc16(data: bytes) -> int:
    crc = 0xFFFF
    for byte in data:
        crc ^= byte << 8
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def _frame_to_bits(frame: bytes) -> np.ndarray:
    arr = np.frombuffer(frame, dtype=np.uint8)
    return np.unpackbits(arr).astype(np.uint8)


def _build_frame(payload: bytes, ecc: bool = False) -> Tuple[bytes, int]:
    if not payload:
        raise _error(ERR_INVALID_PAYLOAD, "盲水印生成失败：载荷不能为空。")
    if ecc:
        if len(payload) > BLIND_ECC_MAX_PAYLOAD_BYTES:
            raise _error(ERR_INVALID_PAYLOAD,
                         f"盲水印生成失败：开启帧纠错时载荷不能超过 {BLIND_ECC_MAX_PAYLOAD_BYTES} 字节（UTF-8 编码后）。")
        frame = bytearray(BLIND_ECC_FRAME_BYTES)
        frame[0] = MAGIC0
        frame[1] = MAGIC1
        frame[2] = VERSION_ECC
        frame[3] = len(payload)
        frame[4:4 + len(payload)] = payload
        parity = reed_solomon.encode_block(bytes(frame[:BLIND_ECC_DATA_BYTES]), BLIND_ECC_PARITY_BYTES)
        frame[BLIND_ECC_DATA_BYTES:] = parity
        return bytes(frame), BLIND_ECC_FRAME_BITS
    if len(payload) > BLIND_PAYLOAD_BYTES:
        raise _error(ERR_INVALID_PAYLOAD, "盲水印生成失败：载荷不能超过 58 字节（UTF-8 编码后）。")
    legacy = len(payload) <= BLIND_LEGACY_PAYLOAD_BYTES
    frame_bytes = BLIND_LEGACY_FRAME_BYTES if legacy else BLIND_FRAME_BYTES
    frame_bits = BLIND_LEGACY_FRAME_BITS if legacy else BLIND_FRAME_BITS
    crc_index = frame_bytes - 2
    frame = bytearray(frame_bytes)
    frame[0] = MAGIC0
    frame[1] = MAGIC1
    frame[2] = VERSION_LEGACY if legacy else VERSION
    frame[3] = len(payload)
    frame[4:4 + len(payload)] = payload
    crc = _crc16(bytes(frame[:crc_index]))
    frame[crc_index] = (crc >> 8) & 0xFF
    frame[crc_index + 1] = crc & 0xFF
    return bytes(frame), frame_bits


def _parse_frame(frame: bytes, frame_bytes: int) -> Optional[bytes]:
    if frame_bytes not in (BLIND_LEGACY_FRAME_BYTES, BLIND_FRAME_BYTES):
        return None
    legacy_version = VERSION_LEGACY if frame_bytes == BLIND_LEGACY_FRAME_BYTES else VERSION
    if len(frame) < frame_bytes or frame[0] != MAGIC0 or frame[1] != MAGIC1 or frame[2] != legacy_version:
        return None
    max_payload = BLIND_LEGACY_PAYLOAD_BYTES if frame_bytes == BLIND_LEGACY_FRAME_BYTES else BLIND_PAYLOAD_BYTES
    length = frame[3]
    if length == 0 or length > max_payload:
        return None
    crc_index = frame_bytes - 2
    expected = (frame[crc_index] << 8) | frame[crc_index + 1]
    if _crc16(frame[:crc_index]) != expected:
        return None
    return bytes(frame[4:4 + length])


def _parse_frame_ecc(frame: bytes) -> Optional[bytes]:
    """解析 v3 帧：72 字节以内的 64 字节帧先做 RS 纠错（≤8 字节错），再校验头与长度。"""
    if len(frame) < BLIND_ECC_FRAME_BYTES:
        return None
    codeword = bytes(frame[:BLIND_ECC_FRAME_BYTES])
    data = reed_solomon.decode_block(codeword[:BLIND_ECC_DATA_BYTES],
                                     codeword[BLIND_ECC_DATA_BYTES:], BLIND_ECC_PARITY_BYTES)
    if data is None:
        return None
    if data[0] != MAGIC0 or data[1] != MAGIC1 or data[2] != VERSION_ECC:
        return None
    length = data[3]
    if length == 0 or length > BLIND_ECC_MAX_PAYLOAD_BYTES:
        return None
    return bytes(data[4:4 + length])


def _size_supported(width: int, height: int) -> bool:
    return (width > 0 and height > 0 and width <= BLIND_IMAGE_MAX_SIDE
            and height <= BLIND_IMAGE_MAX_SIDE and width * height <= BLIND_IMAGE_MAX_PIXELS)


def _block_count_for_size(width: int, height: int) -> int:
    padded_width = width + (width & 1)
    padded_height = height + (height & 1)
    ca_width = padded_width // 2
    ca_height = padded_height // 2
    return (ca_width // BLIND_BLOCK_SIZE) * (ca_height // BLIND_BLOCK_SIZE)


def _validate_image_size(width: int, height: int, frame_bits: int) -> None:
    blocks = _block_count_for_size(width, height)
    if blocks < frame_bits:
        minimum = "128×128" if frame_bits == BLIND_LEGACY_FRAME_BITS else "约 184×184"
        raise _error(ERR_IMAGE_TOO_SMALL,
                     f"盲水印处理失败：图片至少需要 {minimum} 像素（256-bit 帧需 256 个分块，512-bit 帧需 512 个分块）。")


# ---------------------------------------------------------------------------
# 像素/通道计算
# ---------------------------------------------------------------------------

def _rgba_to_yuv_band(tile_rgba: np.ndarray) -> np.ndarray:
    """tile_rgba: (...,8,8,4) uint8，返回 (...,3,8,8) float32 YUV；越界像素 rgb=0, a=0 处也按 0 处理。"""
    r = tile_rgba[..., 0].astype(np.float64)
    g = tile_rgba[..., 1].astype(np.float64)
    b = tile_rgba[..., 2].astype(np.float64)
    y = 0.299 * r + 0.587 * g + 0.114 * b
    u = -0.168736 * r - 0.331264 * g + 0.5 * b + 128.0
    v = 0.5 * r - 0.418688 * g - 0.081312 * b + 128.0
    # 先按 C 的 float 平面存储精度舍入
    return np.stack([y.astype(np.float32), u.astype(np.float32), v.astype(np.float32)], axis=-3)



def _zero_out_of_bounds(channels: np.ndarray, rows: int, width: int) -> np.ndarray:
    """把 8×8 瓦片中超出图像范围的像素通道清零（C 中 outValues 初始为 0，不参与 YUV 转换）。"""
    col_tiles = channels.shape[0]
    mask = np.zeros((col_tiles, 8, 8), dtype=bool)
    for bj in range(col_tiles):
        cols = min(8, width - bj * 8)
        if cols > 0 and rows > 0:
            mask[bj, :rows, :cols] = True
    return np.where(mask[:, None, :, :], channels, 0.0).astype(np.float32)


def _yuv_band_to_rgba(channels: np.ndarray) -> np.ndarray:
    """channels: (...,3,8,8) float32 -> (...,8,8,4) uint8。"""
    yy = channels[..., 0, :, :].astype(np.float64)
    uu = channels[..., 1, :, :].astype(np.float64) - 128.0
    vv = channels[..., 2, :, :].astype(np.float64) - 128.0
    r = yy + 1.402 * vv
    g = yy - 0.344136 * uu - 0.714136 * vv
    b = yy + 1.772 * uu
    out = np.empty(channels.shape[:-3] + channels.shape[-2:] + (4,), dtype=np.uint8)
    out[..., 0] = clamp_pixel_c(r)
    out[..., 1] = clamp_pixel_c(g)
    out[..., 2] = clamp_pixel_c(b)
    out[..., 3] = 255
    return out


def _adaptive_strength_scale(tiles: np.ndarray, opts: BlindWatermarkOptions) -> np.ndarray:
    """按 8×8 亮度瓦片计算自适应强度缩放（支持批量）。tiles: (N,8,8) float64。"""
    n = tiles.shape[0]
    if not opts.adaptive_strength or opts.d1 <= 0.0:
        return np.ones(n, dtype=np.float64)
    base_strength = opts.d1 / 1.5
    if base_strength <= 0.0:
        return np.ones(n, dtype=np.float64)
    a = tiles[:, 0::2, 0::2]
    b = tiles[:, 0::2, 1::2]
    c = tiles[:, 1::2, 0::2]
    d = tiles[:, 1::2, 1::2]
    detail = (np.abs(a - b) + np.abs(c - d) + np.abs(a - c) + np.abs(b - d)) * 0.25
    metric = np.mean(detail, axis=(1, 2))
    t = np.clip((metric - 2.0) / 22.0, 0.0, 1.0)
    high_strength = 34.0 if base_strength < 34.0 else base_strength * (34.0 / 28.0)
    target = base_strength + (high_strength - base_strength) * t
    scale = target / base_strength
    return np.clip(scale, 1.0, 1.5)


def _block_is_uniform_fill(block: np.ndarray) -> np.ndarray:
    """block: (...,4,4) float64 -> bool。"""
    mean = np.mean(block, axis=(-2, -1))
    variance = np.mean(block * block, axis=(-2, -1)) - mean * mean
    mean_y = mean * 0.5
    return (variance < 1.0) & ((mean_y < 2.0) | (mean_y > 253.0))


def _block_vote_weight(block: np.ndarray, value: np.ndarray) -> np.ndarray:
    mean = np.mean(block, axis=(-2, -1))
    variance = np.mean(block * block, axis=(-2, -1)) - mean * mean
    variance = np.maximum(variance, 0.0)
    mean_y = mean * 0.5
    clip_weight = np.ones_like(mean)
    clip_weight = np.where(mean_y > 235.0, (255.0 - mean_y) / 20.0, clip_weight)
    clip_weight = np.where(mean_y < 20.0, mean_y / 20.0, clip_weight)
    clip_weight = np.clip(clip_weight, 0.05, 1.0)
    texture = np.clip(variance / 400.0, 0.0, None)
    texture_weight = 0.35 + 0.65 * np.minimum(texture, 1.0)
    confidence = np.clip(np.abs(value - 0.5) * 2.0, 0.0, 1.0)
    confidence_weight = 0.5 + 0.5 * confidence
    return clip_weight * texture_weight * confidence_weight


# ---------------------------------------------------------------------------
# 块级嵌入 / 提取（批量，严格复刻 C 单块运算顺序）
# ---------------------------------------------------------------------------

# 可见性优化时奇异值量化保留的判决安全余量（相对于 0.5 判决边界，单位为量化步长的比例）。
# 原实现总是量化到 0.25/0.75 量化中心；优化后已位于正确侧的块保持不变，未位于正确侧的块
# 仅移动到 0.5±0.08 的安全边界，显著减小不必要的低频谱扰动；0.08 为兼顾旋转/缩放恢复的实测平衡值。
BLIND_VISIBILITY_DECISION_MARGIN = 0.08

# P5 纹理块可见性优化判决余量（texture_visibility 开启时 detail>=4 的块使用）。
# 实测（reports/attack_matrix_p5_quality.md）：纹理区 PSNR +1.2..1.6dB，但安全边界 0.35/0.65
# 的噪声容限低于居中量化 0.25/0.75，强 JPEG/复合攻击下成功率可能下降——画质优先场景才开启，
# 默认关闭。与 iOS 端 QCBlindVisibilityTextureDecisionMarginInternal 对齐。
BLIND_VISIBILITY_TEXTURE_DECISION_MARGIN = 0.15

# 软投票固定阈值/k-means 均失败后的回退阈值序列：几何恢复/重编码后分布整体偏移时依次尝试，
# 依靠帧头、版本与 CRC16 严格校验避免误识别。与 iOS 端 QCBlindDecodeFallbackThresholdsInternal 逐项对齐。
BLIND_DECODE_FALLBACK_THRESHOLDS = (0.45, 0.55, 0.4, 0.6, 0.35, 0.65)

# 亮度攻击补偿候选：整体亮度乘以 g 后奇异值近似乘以 g，用 d1*g/d2*g 重新解调可恢复量化相位。
# 仅在标准候选链全部失败后尝试（提取端附加回退，不改嵌入位流）。与 iOS 端
# QCBlindDecodeGainCandidatesInternal 逐项对齐。
BLIND_DECODE_GAIN_CANDIDATES = (1.2, 0.8, 1.1, 0.9)


# 仅对低细节平滑块启用可见性优化：高频纹理/照片区域继续使用居中量化，保持几何恢复与重编码鲁棒性。
BLIND_VISIBILITY_SMOOTH_DETAIL_LIMIT = 4.0

# 饱和块余量压缩（saturation_headroom 开启时）：8×8 通道瓦片的 min<16 或 max>239 视为饱和块，
# 将该通道全部像素向 128 收缩到 0.95 倍，为嵌入 delta 留出不被 0/255 截断的余量。
# 与 iOS 端 QCBlindSaturationHeadroomLow/High/Scale 对齐。
BLIND_SATURATION_HEADROOM_LOW = 16.0
BLIND_SATURATION_HEADROOM_HIGH = 239.0
BLIND_SATURATION_HEADROOM_SCALE = 0.95


def _apply_saturation_headroom(tiles: np.ndarray) -> None:
    """tiles: (..., 3, 8, 8) float32，就地修改：饱和通道瓦片向 128 收缩（与 iOS QCBlindApplySaturationHeadroom 一致）。"""
    vmin = tiles.min(axis=(-2, -1), keepdims=True)
    vmax = tiles.max(axis=(-2, -1), keepdims=True)
    mask = (vmin < BLIND_SATURATION_HEADROOM_LOW) | (vmax > BLIND_SATURATION_HEADROOM_HIGH)
    if not np.any(mask):
        return
    compressed = (128.0 + (tiles.astype(np.float64) - 128.0) * BLIND_SATURATION_HEADROOM_SCALE).astype(np.float32)
    np.copyto(tiles, np.where(mask, compressed, tiles))


# 高光余量软拐点（highlight_headroom 开启时）：任一通道值 > 200 时按 200 + (v - 200) * 0.10 压缩，
# 最大约 205.5，为提亮类攻击留出不被 255 截断的余量。与 iOS QCBlindHighlightHeadroomThreshold/Scale 对齐。
BLIND_HIGHLIGHT_HEADROOM_THRESHOLD = 200.0
BLIND_HIGHLIGHT_HEADROOM_SCALE = 0.10


def _apply_highlight_headroom(tiles: np.ndarray) -> None:
    """tiles: (..., 3, 8, 8) float32，就地修改：高光通道值按软拐点向 200 压缩（与 iOS QCBlindApplyHighlightHeadroom 一致）。"""
    mask = tiles > BLIND_HIGHLIGHT_HEADROOM_THRESHOLD
    if not np.any(mask):
        return
    knee = (BLIND_HIGHLIGHT_HEADROOM_THRESHOLD +
            (tiles.astype(np.float64) - BLIND_HIGHLIGHT_HEADROOM_THRESHOLD) * BLIND_HIGHLIGHT_HEADROOM_SCALE).astype(np.float32)
    np.copyto(tiles, np.where(mask, knee, tiles))


# 嵌入批处理的大带分组条带数：32 个 8 行条带合并为 256 行大带，
# 瓦片平铺/回写与 YUV/cA 等逐元素运算按大带批处理，摊薄 numpy 调度开销；
# 块级嵌入（dct4/SVD）保持与逐条带实现完全相同的每批形状与调用顺序，
# 避免 BLAS 分块舍入随批量变化改动末位结果（位流不变）。
BLIND_EMBED_BAND_GROUP = 32


def _block_detail_for_visibility(original: np.ndarray) -> np.ndarray:
    """original: (N,4,4)，返回相邻 cA 系数平均绝对差；公式和阈值与 iOS 端一致（浮点归约顺序可能不同）。"""
    dx = np.mean(np.abs(original[:, :, 1:] - original[:, :, :-1]), axis=(1, 2))
    dy = np.mean(np.abs(original[:, 1:, :] - original[:, :-1, :]), axis=(1, 2))
    return (dx + dy) * 0.5


def _quantize_sigma_visibility(sigma: np.ndarray, d: np.ndarray, bits: np.ndarray,
                               margin=BLIND_VISIBILITY_DECISION_MARGIN) -> np.ndarray:
    """在保证提取端判决正确的前提下，将奇异值对齐到当前量化周期内 0.5±margin 的安全边界；判定分支和常量与 iOS 端一致。

    :param margin: 标量或逐块数组（纹理块可见性优化时平滑/纹理使用不同余量）。
    """
    b = bits.astype(np.float64)
    q = sigma / d
    base = np.floor(q)
    rem = q - base
    keep = np.where(b > 0.5, rem >= 0.5 + margin, rem <= 0.5 - margin)
    target = (base + 0.5 + margin * (2.0 * b - 1.0)) * d
    return np.where(keep, sigma, target)


def _embed_blocks(original: np.ndarray, block_indices: np.ndarray, bits: np.ndarray,
                  opts: BlindWatermarkOptions, strength_scales: np.ndarray) -> np.ndarray:
    """original: (N,4,4) float64；返回 delta (N,4,4) float64。"""
    n = original.shape[0]
    coef = dct4_forward(original)
    if n == 0:
        return np.zeros_like(original)
    if opts.fast_mode:
        shuffled = coef
        perm_arr = None
    else:
        # 逐块置换改为按整批向量化生成，结果与逐块 build_block_permutation 逐项一致。
        perm_arr = build_block_permutations(opts.password_image, block_indices)
        flat = coef.reshape(n, 16)
        shuffled = np.take_along_axis(flat, perm_arr, axis=1).reshape(n, 4, 4)
    u, sigma, v = svd4_batch(shuffled)
    d1 = opts.d1 * strength_scales
    d2 = opts.d2 * strength_scales
    bit_values = bits.astype(np.float64)
    optimize_mask = None
    visibility_margin = BLIND_VISIBILITY_DECISION_MARGIN
    if opts.visibility_optimized:
        detail = _block_detail_for_visibility(original)
        smooth_mask = detail < BLIND_VISIBILITY_SMOOTH_DETAIL_LIMIT
        if opts.texture_visibility:
            # P5：纹理块也做安全边界量化，但用更保守余量保留重编码容限。
            optimize_mask = np.ones(n, dtype=bool)
            visibility_margin = np.where(smooth_mask, BLIND_VISIBILITY_DECISION_MARGIN,
                                         BLIND_VISIBILITY_TEXTURE_DECISION_MARGIN)
        else:
            optimize_mask = smooth_mask
    base0_legacy = np.floor(sigma[:, 0] / d1)
    new0 = (base0_legacy + 0.25 + 0.5 * bit_values) * d1
    if optimize_mask is not None:
        new0_vis = _quantize_sigma_visibility(sigma[:, 0], d1, bits, visibility_margin)
        new0 = np.where(optimize_mask, new0_vis, new0)
    modified = shuffled + (new0 - sigma[:, 0])[:, None, None] * u[:, :, 0][:, :, None] * v[:, :, 0][:, None, :]
    if not opts.fast_mode and np.any(d2 > 0.0):
        use_second = d2 > 0.0
        if np.any(use_second):
            d2_safe = np.where(use_second, d2, 1.0)
            base1 = np.floor(sigma[:, 1] / d2_safe)
            new1 = (base1 + 0.25 + 0.5 * bit_values) * d2
            if optimize_mask is not None:
                new1_vis = _quantize_sigma_visibility(sigma[:, 1], d2_safe, bits, visibility_margin)
                new1 = np.where(optimize_mask, new1_vis, new1)
            delta1 = np.where(use_second, new1 - sigma[:, 1], 0.0)
            modified = modified + delta1[:, None, None] * u[:, :, 1][:, :, None] * v[:, :, 1][:, None, :]
    if opts.fast_mode:
        restored = modified
    else:
        inv_perm = np.argsort(perm_arr, axis=1)
        restored = np.take_along_axis(modified.reshape(n, 16), inv_perm, axis=1).reshape(n, 4, 4)
    new_block = dct4_inverse(restored)
    return (new_block - original) * 0.5


def _extract_block_values(blocks: np.ndarray, block_indices: np.ndarray,
                          opts: BlindWatermarkOptions, strength_scales: np.ndarray,
                          collect_sigma: bool = False):
    """blocks: (N,4,4) float64；返回 0..1 软投票值 (N,)。

    :param collect_sigma: 为 True 时额外返回 ``(sigma0, sigma1, d1, d2)``，供亮度增益补偿候选
        以不同量化步长重新解调（无需重做 DCT/SVD）。
    """
    n = blocks.shape[0]
    if n == 0:
        empty = np.zeros(0, dtype=np.float64)
        return (empty, (empty, empty, empty, empty)) if collect_sigma else empty
    coef = dct4_forward(blocks)
    if opts.fast_mode:
        shuffled = coef
    else:
        # 逐块置换改为按整批向量化生成，结果与逐块 build_block_permutation 逐项一致。
        perm_arr = build_block_permutations(opts.password_image, block_indices)
        flat = coef.reshape(n, 16)
        shuffled = np.take_along_axis(flat, perm_arr, axis=1).reshape(n, 4, 4)
    sigma = singular_values4_batch(shuffled)
    d1 = opts.d1 * strength_scales
    d2 = opts.d2 * strength_scales
    value = demodulate_sigma(sigma[:, 0], d1)
    if not opts.fast_mode and np.any(d2 > 0.0):
        second = demodulate_sigma(sigma[:, 1], np.where(d2 > 0.0, d2, 1.0))
        value = np.where(d2 > 0.0, (value * 3.0 + second) / 4.0, value)
    value = np.clip(value, 0.0, 1.0)
    if collect_sigma:
        return value, (sigma[:, 0], sigma[:, 1], d1, d2)
    return value


def _embed_bits_pixels(rgba: np.ndarray, wm_bits: np.ndarray, bit_count: int,
                       affine_mapping: bool, opts: BlindWatermarkOptions,
                       cancel: Optional[Callable[[], bool]] = None) -> np.ndarray:
    """逐 8×8 瓦片嵌入比特，返回新 RGBA8。

    以 BLIND_EMBED_BAND_GROUP 个 8 行条带为一组批处理：瓦片平铺/回写用
    pad+reshape+transpose 纯数据搬移，YUV/cA 等逐元素运算按大带批处理；
    块级嵌入（dct4/SVD）保持原每批形状与调用顺序，float32 中间舍入与
    逐条带实现逐字节一致。
    """
    height, width = rgba.shape[:2]
    if not _size_supported(width, height):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    _check_cancel(cancel)
    padded_width = width + (width & 1)
    padded_height = height + (height & 1)
    block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
    block_rows = (padded_height // 2) // BLIND_BLOCK_SIZE
    if affine_mapping:
        multiplier, offset = prepare_bit_mapping(opts.password_image, bit_count)
    else:
        multiplier, offset = 1, 0

    output = np.empty_like(rgba)
    band_count = math.ceil(height / 8)
    column_tiles = math.ceil(width / 8)
    channel_count = 1 if opts.luma_only else BLIND_CHANNEL_COUNT
    valid_cols = min(block_cols, column_tiles)
    tile_width = column_tiles * 8

    # 越界清零掩码（与 _zero_out_of_bounds 逐条带计算结果一致）：
    # 列方向对全部分组相同，行方向仅每组最后一个条带可能不足 8 行。
    col_counts = np.clip(width - np.arange(column_tiles) * 8, 0, 8)
    col_ok = np.arange(8)[None, :] < col_counts[:, None]  # (colTiles,8)

    for group_start in range(0, band_count, BLIND_EMBED_BAND_GROUP):
        _check_cancel(cancel)
        group_bands = min(BLIND_EMBED_BAND_GROUP, band_count - group_start)
        y0 = group_start * 8
        rows_total = min(group_bands * 8, height - y0)
        # 平铺到 (G,colTiles,8,8,4) 瓦片：超出宽度/高度补 0（与 C 中 memset 0 后读取一致）
        padded = np.zeros((group_bands * 8, tile_width, 4), dtype=np.uint8)
        padded[:rows_total, :width, :] = rgba[y0:y0 + rows_total, :, :]
        tile_rgba = (padded.reshape(group_bands, 8, column_tiles, 8, 4)
                     .transpose(0, 2, 1, 3, 4).reshape(-1, 8, 8, 4))
        channels = _rgba_to_yuv_band(tile_rgba).reshape(group_bands, column_tiles, 3, 8, 8)
        row_counts = np.clip(height - (group_start + np.arange(group_bands)) * 8, 0, 8)
        row_ok = np.arange(8)[None, :] < row_counts[:, None]  # (G,8)
        bounds_mask = row_ok[:, None, :, None] & col_ok[None, :, None, :]  # (G,colTiles,8,8)
        channels = np.where(bounds_mask[:, :, None, :, :], channels, 0.0).astype(np.float32)

        g_valid = min(group_bands, max(0, block_rows - group_start))
        if g_valid > 0 and valid_cols > 0:
            valid_tiles = channels[:g_valid, :valid_cols]  # (G,V,3,8,8) 视图
            if opts.highlight_headroom:
                # 嵌入前先做高光余量软拐点压缩（抗提亮类攻击）。
                _apply_highlight_headroom(valid_tiles)
            if opts.saturation_headroom:
                # 嵌入前先对饱和瓦片做余量压缩，避免 delta 被 0/255 截断（不改提取端逻辑）。
                _apply_saturation_headroom(valid_tiles)
            # 计算各通道 4×4 cA：C 中先以 float32 求 2×2 和的一半再转 double
            c0 = valid_tiles[:, :, :, 0::2, 0::2].astype(np.float64)
            c1 = valid_tiles[:, :, :, 0::2, 1::2].astype(np.float64)
            c2 = valid_tiles[:, :, :, 1::2, 0::2].astype(np.float64)
            c3 = valid_tiles[:, :, :, 1::2, 1::2].astype(np.float64)
            original_ca = (0.5 * (c0 + c1 + c2 + c3)).astype(np.float32).astype(np.float64)
            # 块下标按（条带，列）行优先展开，与逐条带批处理顺序一一对应
            block_indices = ((group_start + np.arange(g_valid, dtype=np.int64))[:, None] * block_cols
                             + np.arange(valid_cols, dtype=np.int64)[None, :])
            if affine_mapping:
                bit_idx = ((block_indices * multiplier + offset) % bit_count).astype(np.int64)
            else:
                bit_idx = (block_indices % bit_count).astype(np.int64)
            bits = wm_bits[bit_idx] & 1
            if opts.adaptive_strength:
                luma_tiles = valid_tiles[:, :, 0, :, :].astype(np.float64).reshape(-1, 8, 8)
                scales = _adaptive_strength_scale(luma_tiles, opts).reshape(g_valid, valid_cols)
            else:
                scales = np.ones((g_valid, valid_cols), dtype=np.float64)
            # 块级嵌入保持与逐条带实现完全相同的每批形状（V=valid_cols）与调用顺序：
            # dct4 的 einsum+tensordot 底层 BLAS 分块舍入随批量 N 变化，扩大该批量会
            # 改变末位舍入并经量化边界放大为可见像素差，故此处不合并条带批量。
            for g in range(g_valid):
                _check_cancel(cancel)
                for c in range(channel_count):
                    orig = original_ca[g, :, c, :, :]
                    delta = _embed_blocks(orig, block_indices[g], bits[g], opts, scales[g])
                    for dy in range(2):
                        for dx in range(2):
                            # (V,4,4) 广播到 2×2 子块
                            sub = valid_tiles[g, :, c, dy::2, dx::2].astype(np.float64)
                            valid_tiles[g, :, c, dy::2, dx::2] = (sub + delta).astype(np.float32)

        out_tiles = _yuv_band_to_rgba(channels.reshape(-1, 3, 8, 8))  # (G*colTiles,8,8,4)
        band_out = (out_tiles.reshape(group_bands, column_tiles, 8, 8, 4)
                    .transpose(0, 2, 1, 3, 4).reshape(group_bands * 8, tile_width, 4))
        output[y0:y0 + rows_total, :, :] = band_out[:rows_total, :width, :]
    _check_cancel(cancel)
    return output


# ---------------------------------------------------------------------------
# 投票、k-means 与帧解码
# ---------------------------------------------------------------------------

def _kmeans_bits(values: np.ndarray) -> Optional[np.ndarray]:
    count = len(values)
    if count == 0:
        return np.zeros(0, dtype=np.uint8)
    min_v = float(np.min(values))
    max_v = float(np.max(values))
    if max_v - min_v < 1e-9:
        return None
    threshold = (min_v + max_v) * 0.5
    for _ in range(300):
        above = values > threshold
        count1 = int(np.sum(above))
        count0 = count - count1
        if count0 == 0 or count1 == 0:
            return None
        new0 = float(np.sum(values[~above])) / count0
        new1 = float(np.sum(values[above])) / count1
        new_threshold = (new0 + new1) * 0.5
        if abs(new_threshold - threshold) < 1e-7:
            threshold = new_threshold
            break
        threshold = new_threshold
    return (values > threshold).astype(np.uint8)


def _decode_payload_text(payload: bytes) -> Optional[str]:
    """把载荷按 UTF-8 解码为文本；任意二进制（非合法 UTF-8）返回 None，保留 payload_data。"""
    if not payload:
        return ""
    try:
        return payload.decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return None


def _decode_with_threshold(averages: np.ndarray, frame_bits: int, use_kmeans: bool,
                           fixed_threshold: float, block_count: int) -> Optional[BlindWatermarkResult]:
    if use_kmeans:
        bits = _kmeans_bits(averages)
        if bits is None:
            return None
    else:
        bits = (averages > fixed_threshold).astype(np.uint8)
    frame_bytes = frame_bits // 8
    frame = np.packbits(bits).tobytes()[:frame_bytes]
    payload = _parse_frame(frame, frame_bytes)
    if payload is None and frame_bytes == BLIND_ECC_FRAME_BYTES:
        # v3 帧：v1/v2 严格校验失败后再尝试 Reed-Solomon 纠错（旧帧不受影响）。
        payload = _parse_frame_ecc(frame)
    if payload is None:
        return None
    ideal = np.where(bits.astype(bool), 0.75, 0.25)
    agree = np.clip(1.0 - np.abs(averages - ideal) * 2.0, 0.0, 1.0)
    confidence = float(np.mean(agree))
    text = _decode_payload_text(payload)
    return BlindWatermarkResult(payload_data=payload, text=text, valid=True,
                                confidence=confidence, block_count=block_count,
                                frame_bits=frame_bits)


def adaptive_margin_thresholds(averages: np.ndarray) -> list[float]:
    """按投票分布自适应生成阈值候选（提取端兜底，不改嵌入位流）。

    先对所有比特均值做 64 桶 Otsu 最大类间方差阈值，再加 30%/70% 分位中点；
    仅在 kmeans 与固定阈值序列全部失败后依次尝试，避免手工枚举固定阈值在
    攻击分布偏移时失配。返回按 4 位小数去重、落在 (0.05, 0.95) 内的候选。
    """
    vals = np.asarray(averages, dtype=np.float64).reshape(-1)
    vals = vals[np.isfinite(vals)]
    if vals.size == 0:
        return []
    vals = np.clip(vals, 0.0, 1.0)
    hist, edges = np.histogram(vals, bins=64, range=(0.0, 1.0))
    centers = (edges[:-1] + edges[1:]) * 0.5
    total = float(vals.size)
    sum_all = float(np.dot(hist.astype(np.float64), centers))
    w0 = 0.0
    sum0 = 0.0
    best_t = 0.5
    best_var = -1.0
    for i in range(len(hist) - 1):
        w0 += float(hist[i])
        sum0 += float(hist[i]) * float(centers[i])
        w1 = total - w0
        if w0 <= 0.0 or w1 <= 0.0:
            continue
        m0 = sum0 / w0
        m1 = (sum_all - sum0) / w1
        var = w0 * w1 * (m0 - m1) * (m0 - m1)
        if var > best_var:
            best_var = var
            best_t = float(edges[i + 1])
    low = float(np.percentile(vals, 30.0))
    high = float(np.percentile(vals, 70.0))
    candidates: list[float] = []
    # 在 Otsu / 分位中点附近以 0.0025 步长细扫 ±0.04：有损压缩（如 H.264）下
    # 投票均值整体平移，正确阈值区间可能只有 0.0025~0.005 宽，粗粒度候选会漏过。
    offsets = [0.0]
    for step in range(1, 17):
        offsets.extend((step * 0.0025, -step * 0.0025))
    for base in (best_t, (low + high) * 0.5):
        for offset in offsets:
            t = round(float(base + offset), 4)
            if 0.05 < t < 0.95 and t not in candidates:
                candidates.append(t)
    return candidates


def _decode_candidate(sums: np.ndarray, counts: np.ndarray, frame_bits: int,
                      opts: BlindWatermarkOptions, block_count: int) -> Optional[BlindWatermarkResult]:
    raw = np.where(counts > 0, sums / np.maximum(counts, 1), 0.5)
    perm = build_watermark_permutation(opts.password_watermark, frame_bits)
    averages = np.zeros(frame_bits, dtype=np.float64)
    averages[perm] = raw
    result = _decode_with_threshold(averages, frame_bits, True, 0.5, block_count)
    if result is not None:
        return result
    result = _decode_with_threshold(averages, frame_bits, False, 0.5, block_count)
    if result is not None:
        return result
    for threshold in BLIND_DECODE_FALLBACK_THRESHOLDS:
        result = _decode_with_threshold(averages, frame_bits, False, threshold, block_count)
        if result is not None:
            return result
    # 固定阈值全部失败后，按本图投票分布自适应生成阈值再兜底。
    for threshold in adaptive_margin_thresholds(averages):
        result = _decode_with_threshold(averages, frame_bits, False, threshold, block_count)
        if result is not None:
            return result
    return None


def _accumulate_frame_votes(rgba: np.ndarray, opts: BlindWatermarkOptions,
                            frame_bits: int, also_luma: bool = False,
                            weighted: bool = False, index_row_offset: int = 0,
                            raw_values: bool = False, collect_sigma: bool = False,
                            per_channel: bool = False):
    """累计一帧的比特投票。

    :param rgba: RGBA8 像素。
    :param opts: 提取选项。
    :param frame_bits: 帧比特数（256 或 512）。
    :param also_luma: 为 True 时同时返回仅亮度通道的投票，避免调用方为 Y-only 模式重复扫描。
    :param weighted: 为 True 时同时累计加权投票 ``(w_sums, w_counts)``，权重见 ``_block_vote_weight``。
    :param index_row_offset: ``rgba`` 为整幅图按 8 像素行对齐裁出的横带时，横带首行对应的块行号，
        用于保持块全局索引不变；0 表示 ``rgba`` 从整幅图第 0 行开始。
    :param raw_values: 为 True 时不做累计，直接返回每个有效块的取值与全局块索引，供调用方
        按多种帧长自行累计（几何搜索打分使用）。
    :param collect_sigma: 为 True 时在返回值末尾追加逐块奇异值记录字典（sigma0/sigma1/d1/d2/
        weight/index/channel），供亮度增益补偿候选重新解调；内部同时累计加权投票。
    :return: ``(sums, counts, block_count)``；``also_luma`` 时追加 ``(luma_sums, luma_counts)``；
        ``weighted`` 时再追加 ``(w_sums, w_counts)``；``raw_values`` 时返回
        ``(values[N, channel_count], block_indices[N], block_count)``。
    """
    height, width = rgba.shape[:2]
    raw_value_parts = [] if raw_values else None
    raw_index_parts = [] if raw_values else None
    padded_width = width + (width & 1)
    padded_height = height + (height & 1)
    block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
    block_rows = (padded_height // 2) // BLIND_BLOCK_SIZE
    sums = np.zeros(frame_bits, dtype=np.float64)
    counts = np.zeros(frame_bits, dtype=np.uint32)
    luma_sums = np.zeros(frame_bits, dtype=np.float64) if also_luma else None
    luma_counts = np.zeros(frame_bits, dtype=np.uint32) if also_luma else None
    w_sums = np.zeros(frame_bits, dtype=np.float64) if weighted else None
    w_counts = np.zeros(frame_bits, dtype=np.float64) if weighted else None
    sigma_parts = [] if collect_sigma else None
    multiplier, offset = prepare_bit_mapping(opts.password_image, frame_bits)
    channel_count = 1 if opts.luma_only else BLIND_CHANNEL_COUNT
    channel_sums = np.zeros((channel_count, frame_bits), dtype=np.float64) if per_channel else None
    channel_counts = np.zeros((channel_count, frame_bits), dtype=np.float64) if per_channel else None
    column_tiles = math.ceil(width / 8)
    for bi in range(block_rows):
        y0 = bi * 8
        rows = min(8, height - y0)
        tile_rgba = np.zeros((column_tiles, 8, 8, 4), dtype=np.uint8)
        band = rgba[y0:y0 + rows, :, :]
        for bj in range(column_tiles):
            x0 = bj * 8
            cols = min(8, width - x0)
            tile_rgba[bj, :rows, :cols, :] = band[:, x0:x0 + cols, :]
        channels = _zero_out_of_bounds(_rgba_to_yuv_band(tile_rgba), rows, width)
        if block_cols > 0:
            valid = channels[:block_cols]  # (blockCols,3,8,8)
            c0 = valid[:, :, 0::2, 0::2].astype(np.float64)
            c1 = valid[:, :, 0::2, 1::2].astype(np.float64)
            c2 = valid[:, :, 1::2, 0::2].astype(np.float64)
            c3 = valid[:, :, 1::2, 1::2].astype(np.float64)
            ca = (0.5 * (c0 + c1 + c2 + c3)).astype(np.float32).astype(np.float64)
            block_indices = np.arange((bi + index_row_offset) * block_cols,
                                      (bi + 1 + index_row_offset) * block_cols, dtype=np.int64)
            if opts.adaptive_strength:
                scales = _adaptive_strength_scale(valid[:, 0].astype(np.float64), opts)
            else:
                scales = np.ones(block_cols, dtype=np.float64)
            # 三通道合并为一次批量 SVD 调用，减少逐通道的 numpy 调度开销；
            # 运算顺序与逐通道调用一致，结果逐位相同。
            if channel_count > 1:
                # 合并顺序为 (块, 通道) 行优先，与逐通道逐块调用的下标一一对应。
                merged = ca.reshape(block_cols * channel_count, 4, 4)
                merged_indices = np.repeat(block_indices, channel_count)
                merged_scales = np.repeat(scales, channel_count)
                extracted = _extract_block_values(merged, merged_indices, opts, merged_scales,
                                                  collect_sigma=collect_sigma)
                if collect_sigma:
                    values, sig = extracted
                else:
                    values = extracted
                values = values.reshape(block_cols, channel_count).T
            else:
                merged = ca[:, :1]
                merged_indices = block_indices
                extracted = _extract_block_values(merged.reshape(block_cols, 4, 4), block_indices, opts, scales,
                                                  collect_sigma=collect_sigma)
                if collect_sigma:
                    values, sig = extracted
                else:
                    values = extracted
                values = values[None, :]
            if collect_sigma:
                sigma_parts.append((sig[0], sig[1], sig[2], sig[3], merged_indices))
            if raw_values:
                raw_value_parts.append(np.ascontiguousarray(values.T))
                raw_index_parts.append(block_indices)
                continue
            idx = ((block_indices * multiplier + offset) % frame_bits).astype(np.int64)
            if weighted or collect_sigma:
                weight_blocks = merged.reshape(block_cols * channel_count, 4, 4)
                weights = _block_vote_weight(weight_blocks, values.T.reshape(-1)).reshape(block_cols, channel_count).T
                if collect_sigma:
                    sigma_parts[-1] = sigma_parts[-1] + (weights.T.reshape(-1),)
            for c in range(channel_count):
                np.add.at(sums, idx, values[c])
                np.add.at(counts, idx, 1)
                if weighted:
                    np.add.at(w_sums, idx, values[c] * weights[c])
                    np.add.at(w_counts, idx, weights[c])
                if per_channel:
                    np.add.at(channel_sums[c], idx, values[c])
                    np.add.at(channel_counts[c], idx, 1)
            if also_luma:
                # Y 通道即 cA 的第 0 通道，与 luma_only 模式的累计值完全相同。
                np.add.at(luma_sums, idx, values[0])
                np.add.at(luma_counts, idx, 1)
    if raw_values:
        if raw_value_parts:
            return (np.concatenate(raw_value_parts, axis=0), np.concatenate(raw_index_parts, axis=0),
                    block_rows * block_cols)
        return np.zeros((0, channel_count), dtype=np.float64), np.zeros(0, dtype=np.int64), block_rows * block_cols
    result: tuple = (sums, counts, block_rows * block_cols)
    if also_luma:
        result += (luma_sums, luma_counts)
    if weighted:
        result += (w_sums, w_counts)
    if collect_sigma:
        if sigma_parts:
            sigma0 = np.concatenate([p[0] for p in sigma_parts])
            sigma1 = np.concatenate([p[1] for p in sigma_parts])
            d1_arr = np.concatenate([p[2] for p in sigma_parts])
            d2_arr = np.concatenate([p[3] for p in sigma_parts])
            index_arr = np.concatenate([p[4] for p in sigma_parts])
            weight_arr = np.concatenate([p[5] for p in sigma_parts])
        else:
            sigma0 = sigma1 = d1_arr = d2_arr = weight_arr = np.zeros(0, dtype=np.float64)
            index_arr = np.zeros(0, dtype=np.int64)
        channel_arr = np.tile(np.arange(channel_count, dtype=np.int64), len(index_arr) // max(channel_count, 1))
        result += ({"sigma0": sigma0, "sigma1": sigma1, "d1": d1_arr, "d2": d2_arr,
                    "weight": weight_arr, "index": index_arr, "channel": channel_arr},)
    if per_channel:
        result += ({"channel_sums": channel_sums, "channel_counts": channel_counts},)
    return result


def _gain_votes_from_sigma(sig: dict, opts: BlindWatermarkOptions, frame_bits: int, gain: float):
    """用亮度增益补偿后的量化步长重新解调已收集的奇异值并累计投票（无需重做 DCT/SVD）。

    解调与混合顺序与 ``_extract_block_values`` 完全一致，仅把 d1/d2 乘以 gain。
    返回 ``(sums, counts, w_sums, w_counts, luma_sums, luma_counts)``。
    """
    sigma0, sigma1 = sig["sigma0"], sig["sigma1"]
    d1 = sig["d1"] * gain
    d2 = sig["d2"] * gain
    value = demodulate_sigma(sigma0, d1)
    if not opts.fast_mode and np.any(d2 > 0.0):
        second = demodulate_sigma(sigma1, np.where(d2 > 0.0, d2, 1.0))
        value = np.where(d2 > 0.0, (value * 3.0 + second) / 4.0, value)
    value = np.clip(value, 0.0, 1.0)
    multiplier, offset = prepare_bit_mapping(opts.password_image, frame_bits)
    idx = ((sig["index"] * multiplier + offset) % frame_bits).astype(np.int64)
    weight = sig["weight"]
    sums = np.zeros(frame_bits, dtype=np.float64)
    counts = np.zeros(frame_bits, dtype=np.uint32)
    w_sums = np.zeros(frame_bits, dtype=np.float64)
    w_counts = np.zeros(frame_bits, dtype=np.float64)
    np.add.at(sums, idx, value)
    np.add.at(counts, idx, 1)
    np.add.at(w_sums, idx, value * weight)
    np.add.at(w_counts, idx, weight)
    luma_mask = sig["channel"] == 0
    luma_sums = np.zeros(frame_bits, dtype=np.float64)
    luma_counts = np.zeros(frame_bits, dtype=np.uint32)
    np.add.at(luma_sums, idx[luma_mask], value[luma_mask])
    np.add.at(luma_counts, idx[luma_mask], 1)
    return sums, counts, w_sums, w_counts, luma_sums, luma_counts


def _decode_gain_candidates(rgba: np.ndarray, opts: BlindWatermarkOptions, blocks: int,
                            want_luma: bool) -> Optional[BlindWatermarkResult]:
    """标准候选链失败后的亮度增益补偿：一次收集扫描 + 逐增益纯算术重解调。"""
    acc = _accumulate_frame_votes(rgba, opts, BLIND_FRAME_BITS, also_luma=want_luma,
                                  weighted=True, collect_sigma=True)
    sig = acc[-1]
    if len(sig["index"]) == 0:
        return None
    total_blocks = blocks * (1 if opts.luma_only else BLIND_CHANNEL_COUNT)
    for gain in BLIND_DECODE_GAIN_CANDIDATES:
        for bits in (BLIND_LEGACY_FRAME_BITS, BLIND_FRAME_BITS):
            if bits == BLIND_FRAME_BITS and blocks < BLIND_FRAME_BITS:
                continue
            sums, counts, w_sums, w_counts, luma_sums, luma_counts = _gain_votes_from_sigma(sig, opts, bits, gain)
            result = _decode_candidate(sums, counts, bits, opts, total_blocks)
            if result is None:
                result = _decode_candidate(w_sums, w_counts, bits, opts, blocks)
            if result is None and want_luma:
                result = _decode_candidate(luma_sums, luma_counts, bits, opts, blocks)
            if result is not None:
                return result
    return None


def _channel_separation(averages: np.ndarray) -> float:
    """逐通道票分布分离度：0.5 偏差均值（越大判别力越强）。"""
    if averages.size == 0:
        return 0.0
    vals = np.clip(averages, 0.0, 1.0)
    return float(np.mean(np.abs(vals - 0.5)))


def _decode_channel_adaptive(channel_votes: Optional[dict], frame_bits: int,
                             opts: BlindWatermarkOptions, blocks: int
                             ) -> Optional[BlindWatermarkResult]:
    """逐通道（Y/U/V）自适应候选：按票分布分离度排序尝试单通道与 top 融合。"""
    if not channel_votes:
        return None
    sums = channel_votes.get("channel_sums")
    counts = channel_votes.get("channel_counts")
    if sums is None or counts is None or sums.shape[0] <= 1:
        return None
    ranked: list[tuple[float, int]] = []
    for c in range(sums.shape[0]):
        raw = np.where(counts[c] > 0, sums[c] / np.maximum(counts[c], 1.0), 0.5)
        ranked.append((_channel_separation(raw), c))
    ranked.sort(key=lambda item: item[0], reverse=True)
    # 1) 单通道按分离度降序尝试
    for _sep, c in ranked:
        result = _decode_candidate(sums[c], counts[c], frame_bits, opts, blocks)
        if result is not None:
            return result
    # 2) 高置信通道融合
    for top in (2, 3):
        if len(ranked) < top:
            continue
        fused_sums = np.zeros(frame_bits, dtype=np.float64)
        fused_counts = np.zeros(frame_bits, dtype=np.float64)
        for sep, c in ranked[:top]:
            weight = max(float(sep), 1e-6)
            fused_sums += sums[c] * weight
            fused_counts += counts[c] * weight
        result = _decode_candidate(fused_sums, fused_counts, frame_bits, opts, blocks)
        if result is not None:
            return result
    return None


def _decode_pixel_frame(rgba: np.ndarray, opts: BlindWatermarkOptions,
                        also_luma: bool = False, try_gains: bool = False,
                        channel_adaptive: bool = False) -> Optional[BlindWatermarkResult]:
    """解码一帧；``also_luma`` 为 True 时同时尝试仅亮度通道（返回值不变，仅避免重复扫描）。

    ``try_gains`` 为 True 时，标准候选链全部失败后追加亮度增益补偿候选（提取端附加回退，
    不改嵌入位流；成功路径与旧行为完全一致）。
    ``channel_adaptive`` 为 True 时，在旧候选链全部失败后追加逐通道（Y/U/V）自适应候选，
    默认关闭；开启时旧链能成功的结果与顺序完全不变。
    """
    width, height = rgba.shape[1], rgba.shape[0]
    block_count = _block_count_for_size(width, height)
    if block_count < BLIND_LEGACY_FRAME_BITS:
        raise _error(ERR_IMAGE_TOO_SMALL, "盲水印处理失败：图片至少需要 128×128 像素（256-bit 帧需 256 个分块，512-bit 帧需 512 个分块）。")
    want_luma = also_luma and not opts.luma_only
    want_adaptive = bool(channel_adaptive) and not opts.luma_only

    def _scan(bits: int, per_channel: bool = False):
        # 同一次扫描同时产出：等权、加权（纹理/裁剪/置信度）、仅亮度三套投票。
        acc = _accumulate_frame_votes(rgba, opts, bits, also_luma=want_luma, weighted=True,
                                      per_channel=per_channel)
        # 返回顺序固定为 (sums, counts, n, [luma_sums, luma_counts], w_sums, w_counts, [channel_votes])。
        sums, counts, n = acc[0], acc[1], acc[2]
        idx = 3
        if want_luma:
            luma_sums, luma_counts = acc[idx], acc[idx + 1]
            idx += 2
        else:
            luma_sums = luma_counts = None
        w_sums, w_counts = acc[idx], acc[idx + 1]
        idx += 2
        channel_votes = acc[idx] if per_channel else None
        return sums, counts, n, luma_sums, luma_counts, w_sums, w_counts, channel_votes

    (sums256, counts256, blocks, luma_sums256, luma_counts256, w_sums256, w_counts256,
     channel_votes256) = _scan(BLIND_LEGACY_FRAME_BITS, per_channel=want_adaptive)
    total_blocks = blocks * (1 if opts.luma_only else BLIND_CHANNEL_COUNT)
    result = _decode_candidate(sums256, counts256, BLIND_LEGACY_FRAME_BITS, opts, total_blocks)
    if result is None:
        # 加权投票作为等权失败的补充候选：JPEG 等有损压缩下置信度更高，不替换等权结果。
        result = _decode_candidate(w_sums256, w_counts256, BLIND_LEGACY_FRAME_BITS, opts, blocks)
    if result is None and want_luma:
        result = _decode_candidate(luma_sums256, luma_counts256, BLIND_LEGACY_FRAME_BITS, opts, blocks)
    channel_votes512 = None
    if result is None and blocks >= BLIND_FRAME_BITS:
        (sums512, counts512, _, luma_sums512, luma_counts512, w_sums512, w_counts512,
         channel_votes512) = _scan(BLIND_FRAME_BITS, per_channel=want_adaptive)
        result = _decode_candidate(sums512, counts512, BLIND_FRAME_BITS, opts, total_blocks)
        if result is None:
            result = _decode_candidate(w_sums512, w_counts512, BLIND_FRAME_BITS, opts, blocks)
        if result is None and want_luma:
            result = _decode_candidate(luma_sums512, luma_counts512, BLIND_FRAME_BITS, opts, blocks)
    if result is None and try_gains:
        result = _decode_gain_candidates(rgba, opts, blocks, want_luma)
    if result is None and want_adaptive:
        result = _decode_channel_adaptive(channel_votes256, BLIND_LEGACY_FRAME_BITS, opts, blocks)
        if result is None and channel_votes512 is not None:
            result = _decode_channel_adaptive(channel_votes512, BLIND_FRAME_BITS, opts, blocks)
    return result


# ---------------------------------------------------------------------------
# 自由水印
# ---------------------------------------------------------------------------

def raw_bits_from_string(text: Optional[str]) -> Tuple[np.ndarray, int]:
    if not text:
        raise _error(ERR_INVALID_PAYLOAD, "自由水印生成失败：文本不能为空。")
    data = text.encode("utf-8")
    if not data:
        raise _error(ERR_INVALID_PAYLOAD, "自由水印生成失败：文本无法按 UTF-8 编码。")
    first = 0
    while first < len(data) and data[first] == 0:
        first += 1
    if first == len(data):
        return np.zeros(1, dtype=np.uint8), 1
    first_byte = data[first]
    leading_zeros = 8 - first_byte.bit_length()
    bits = np.unpackbits(np.frombuffer(data[first:], dtype=np.uint8))
    bits = bits[leading_zeros:].astype(np.uint8)
    return bits, int(len(bits))


def raw_bits_from_bytes(data: bytes) -> Tuple[np.ndarray, int]:
    """把任意二进制数据展开为 0/1 比特数组（高比特在前），用于自由水印。"""
    if data is None or len(data) == 0:
        raise _error(ERR_INVALID_PAYLOAD, "自由水印生成失败：二进制数据不能为空。")
    raw = bytes(data)
    bits = np.unpackbits(np.frombuffer(raw, dtype=np.uint8)).astype(np.uint8)
    return bits, int(len(bits))


def raw_bytes_from_bits(bits: Union[bytes, bytearray, np.ndarray], bit_count: Optional[int] = None) -> bytes:
    """把 0/1 比特数组按高比特在前还原为字节；bit_count 省略时取 bits 长度。"""
    arr = np.frombuffer(bytes(bits), dtype=np.uint8) if not isinstance(bits, np.ndarray) else bits.astype(np.uint8)
    arr = arr & 1
    total = len(arr) if bit_count is None else min(max(0, int(bit_count)), len(arr))
    arr = arr[:total]
    if len(arr) == 0:
        return b""
    pad = (-len(arr)) % 8
    if pad:
        arr = np.concatenate([arr, np.zeros(pad, dtype=np.uint8)])
    return np.packbits(arr).tobytes()


def embed_bytes(image, payload_data: bytes,
                opts: Optional[BlindWatermarkOptions] = None) -> Image.Image:
    """把任意二进制数据按原始比特嵌入自由水印（提取时使用 len(payload_data) * 8 作为 bitCount）。"""
    if image is None:
        raise _error(ERR_NIL_IMAGE, "自由水印生成失败：输入图像为空。")
    bits, bit_count = raw_bits_from_bytes(payload_data)
    return embed_bits(image, bits, opts)


def extract_bytes(image, bit_count: int,
                  opts: Optional[BlindWatermarkOptions] = None) -> bytes:
    """从自由水印中提取原始比特并按字节还原（末尾不足 8 比特自动补 0）。"""
    return raw_bytes_from_bits(extract_raw_bits(image, bit_count, opts), bit_count)


def raw_string_bit_count(text: Optional[str]) -> int:
    if not text:
        return 0
    try:
        _, count = raw_bits_from_string(text)
        return count
    except QCWatermarkError:
        return 0


def _embed_raw_bits(rgba: np.ndarray, original_bits: np.ndarray, bit_count: int,
                    resolved: BlindWatermarkOptions,
                    cancel: Optional[Callable[[], bool]] = None) -> np.ndarray:
    width, height = rgba.shape[1], rgba.shape[0]
    if not _size_supported(width, height):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    _check_cancel(cancel)
    capacity = _block_count_for_size(width, height)
    if bit_count <= 0 or capacity <= bit_count:
        raise _error(ERR_IMAGE_TOO_SMALL,
                     f"自由水印生成失败：图片最多容纳 {max(capacity - 1, 0)} 个比特，当前水印需要 {bit_count} 个比特。")
    perm = build_watermark_permutation(resolved.password_watermark, bit_count)
    shuffled_bits = (original_bits[perm] & 1).astype(np.uint8)
    return _embed_bits_pixels(rgba, shuffled_bits, bit_count, False, resolved, cancel=cancel)


def _extract_raw_averages(rgba: np.ndarray, bit_count: int,
                          resolved: BlindWatermarkOptions,
                          block_mask: Optional[np.ndarray] = None) -> Tuple[np.ndarray, np.ndarray, int]:
    height, width = rgba.shape[:2]
    capacity = _block_count_for_size(width, height)
    if bit_count <= 0 or capacity <= bit_count:
        raise _error(ERR_IMAGE_TOO_SMALL,
                     f"自由水印提取失败：图片最多容纳 {max(capacity - 1, 0)} 个比特，当前需要 {bit_count} 个比特。")
    sums = np.zeros(bit_count, dtype=np.float64)
    counts = np.zeros(bit_count, dtype=np.uint32)
    w_sums = np.zeros(bit_count, dtype=np.float64)
    w_counts = np.zeros(bit_count, dtype=np.float64)
    padded_width = width + (width & 1)
    padded_height = height + (height & 1)
    block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
    block_rows = (padded_height // 2) // BLIND_BLOCK_SIZE
    per_channel_blocks = block_rows * block_cols
    channel_count = 1 if resolved.luma_only else BLIND_CHANNEL_COUNT
    column_tiles = math.ceil(width / 8)
    for bi in range(block_rows):
        y0 = bi * 8
        rows = min(8, height - y0)
        tile_rgba = np.zeros((column_tiles, 8, 8, 4), dtype=np.uint8)
        band = rgba[y0:y0 + rows]
        for bj in range(column_tiles):
            x0 = bj * 8
            cols = min(8, width - x0)
            tile_rgba[bj, :rows, :cols, :] = band[:, x0:x0 + cols, :]
        channels = _zero_out_of_bounds(_rgba_to_yuv_band(tile_rgba), rows, width)
        if block_cols == 0:
            continue
        valid = channels[:block_cols]
        c0 = valid[:, :, 0::2, 0::2].astype(np.float64)
        c1 = valid[:, :, 0::2, 1::2].astype(np.float64)
        c2 = valid[:, :, 1::2, 0::2].astype(np.float64)
        c3 = valid[:, :, 1::2, 1::2].astype(np.float64)
        ca = (0.5 * (c0 + c1 + c2 + c3)).astype(np.float32).astype(np.float64)
        block_indices = np.arange(bi * block_cols, (bi + 1) * block_cols, dtype=np.int64)
        bit_indices = block_indices % bit_count
        if resolved.adaptive_strength:
            scales = _adaptive_strength_scale(valid[:, 0].astype(np.float64), resolved)
        else:
            scales = np.ones(block_cols, dtype=np.float64)
        # 三通道合并为一次批量 SVD 调用；合并顺序 (块, 通道) 行优先，与逐通道逐块调用一一对应。
        merged_blocks = ca[:, :channel_count].reshape(block_cols * channel_count, 4, 4)
        merged_indices = np.repeat(block_indices, channel_count)
        merged_scales = np.repeat(scales, channel_count)
        valid_mask = ~_block_is_uniform_fill(merged_blocks)
        if block_mask is not None:
            valid_mask = valid_mask & np.repeat(block_mask[bi, :block_cols], channel_count)
        if not np.any(valid_mask):
            continue
        values = np.zeros(block_cols * channel_count, dtype=np.float64)
        values[valid_mask] = _extract_block_values(merged_blocks[valid_mask], merged_indices[valid_mask],
                                                   resolved, merged_scales[valid_mask])
        weights = _block_vote_weight(merged_blocks[valid_mask], values[valid_mask])
        idx = np.repeat(bit_indices, channel_count)[valid_mask]
        np.add.at(sums, idx, values[valid_mask])
        np.add.at(counts, idx, 1)
        np.add.at(w_sums, idx, values[valid_mask] * weights)
        np.add.at(w_counts, idx, weights)
    averages = np.where(counts > 0, sums / np.maximum(counts, 1), 0.5)
    weighted = np.where(w_counts > 1e-12, w_sums / np.maximum(w_counts, 1e-12), averages)
    perm = build_watermark_permutation(resolved.password_watermark, bit_count)
    decrypted = np.zeros(bit_count, dtype=np.float64)
    weighted_decrypted = np.zeros(bit_count, dtype=np.float64)
    decrypted[perm] = averages
    weighted_decrypted[perm] = weighted
    total_blocks = per_channel_blocks * BLIND_CHANNEL_COUNT
    return decrypted, weighted_decrypted, total_blocks


def _extract_raw_result(rgba: np.ndarray, bit_count: int,
                        opts: Optional[BlindWatermarkOptions],
                        block_mask: Optional[np.ndarray] = None) -> BlindWatermarkRawResult:
    if bit_count <= 0:
        raise _error(ERR_INVALID_ARGUMENT, "自由水印提取失败：bitCount 必须大于 0。")
    resolved = _resolve_options(opts)
    averages, weighted, total_blocks = _extract_raw_averages(rgba, bit_count, resolved, block_mask)
    bits = _kmeans_bits(averages)
    if bits is None:
        bits = (averages > 0.5).astype(np.uint8)
    ideal = bits.astype(np.float64)
    agreement = np.sum(np.clip(1.0 - np.abs(averages - ideal), 0.0, 1.0))
    bit_data = bits.astype(np.uint8).tobytes()
    byte_count = (bit_count + 7) // 8
    padding = byte_count * 8 - bit_count
    packed = np.zeros(byte_count, dtype=np.uint8)
    for i in range(bit_count):
        if bits[i]:
            pos = padding + i
            packed[pos // 8] |= 1 << (7 - (pos % 8))
    byte_data = packed.tobytes()
    try:
        text = byte_data.decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        text = None
    return BlindWatermarkRawResult(averages=averages.tolist(), weighted_averages=weighted.tolist(),
                                   bits=bit_data, byte_data=byte_data, text=text,
                                   bit_count=bit_count, confidence=float(agreement / bit_count),
                                   block_count=total_blocks)


# ---------------------------------------------------------------------------
# 载体绘制（与 iOS QCCarrierRender.h 逐字节一致的确定性渲染）
# ---------------------------------------------------------------------------

def create_carrier_pixels(width: int, height: int, neutral: bool = False) -> Image.Image:
    """生成盲水印载体图像，像素与 iOS `QCCarrierRenderPixels` 输出一致。"""
    rgba = _carrier.render_carrier_pixels(width, height, 1 if neutral else 0)
    return Image.fromarray(rgba, mode="RGBA")


# ---------------------------------------------------------------------------
# 公开 API（对应 QCBlindWatermark.h）
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# 下采样鲁棒嵌入（downscale_robust，默认关闭；开启时使用半分辨率辅助网格）
# 与 C 共享内核 QCBlindNumericCore.h 的像素辅助函数逐位一致；扩展缺失时回退 NumPy。
# ---------------------------------------------------------------------------

BLIND_DOWNSCALE_CONTRAST_SCALE = 0.9
BLIND_DOWNSCALE_EXTREME_FRACTION = 0.5
BLIND_DOWNSCALE_AMPLIFY = 1.7


def _downscale_compress_channel(v: np.ndarray) -> np.ndarray:
    x = 128.0 + (v.astype(np.float64) - 128.0) * BLIND_DOWNSCALE_CONTRAST_SCALE
    r = np.floor(x + 0.5)
    return np.clip(r, 0.0, 255.0).astype(np.uint8)


def _prepare_downscale_base_fallback(rgba: np.ndarray) -> Tuple[np.ndarray, float]:
    out = rgba.copy()
    rgb = rgba[:, :, :3]
    out[:, :, :3] = np.stack([_downscale_compress_channel(rgb[:, :, c]) for c in range(3)], axis=-1)
    crgb = out[:, :, :3]
    extreme = np.any((crgb < 16) | (crgb > 239), axis=-1)
    return out, float(extreme.mean()) if extreme.size else 0.0


def _half_box_fallback(rgba: np.ndarray) -> np.ndarray:
    h, w = rgba.shape[:2]
    hw, hh = w // 2, h // 2
    src = rgba[:hh * 2, :hw * 2].astype(np.float64).reshape(hh, 2, hw, 2, 4)
    total = (src[:, 0, :, 0, :] + src[:, 0, :, 1, :] + src[:, 1, :, 0, :] + src[:, 1, :, 1, :]) / 4.0
    rounded = np.floor(total + 0.5)
    return np.clip(rounded, 0.0, 255.0).astype(np.uint8)


def _bilinear2_fallback(delta: np.ndarray) -> np.ndarray:
    h, w = delta.shape[:2]
    af = delta.astype(np.float64)
    ys = (np.arange(2 * h, dtype=np.float64) + 0.5) / 2.0 - 0.5
    xs = (np.arange(2 * w, dtype=np.float64) + 0.5) / 2.0 - 0.5
    y0 = np.floor(ys).astype(np.int64)
    ty = ys - y0
    y1 = np.clip(y0 + 1, 0, h - 1)
    y0 = np.clip(y0, 0, h - 1)
    x0 = np.floor(xs).astype(np.int64)
    tx = xs - x0
    x1 = np.clip(x0 + 1, 0, w - 1)
    x0 = np.clip(x0, 0, w - 1)
    tmp = af[y0] * (1.0 - ty)[:, None, None] + af[y1] * ty[:, None, None]
    return tmp[:, x0] * (1.0 - tx)[None, :, None] + tmp[:, x1] * tx[None, :, None]


def _prepare_downscale_base(rgba: np.ndarray) -> Tuple[np.ndarray, float]:
    if _numeric_module.has_c_numeric_kernel():
        h, w = rgba.shape[:2]
        raw, extreme = _numeric_module._C_NUMERIC.prepare_downscale_base(rgba.tobytes(), w, h)
        return np.frombuffer(raw, dtype=np.uint8).reshape(h, w, 4).copy(), float(extreme)
    return _prepare_downscale_base_fallback(rgba)


def _half_box(rgba: np.ndarray) -> np.ndarray:
    if _numeric_module.has_c_numeric_kernel():
        h, w = rgba.shape[:2]
        raw = _numeric_module._C_NUMERIC.half_box(rgba.tobytes(), w, h)
        return np.frombuffer(raw, dtype=np.uint8).reshape(h // 2, w // 2, 4).copy()
    return _half_box_fallback(rgba)


def _compose_downscale_robust(base: np.ndarray, half_base: np.ndarray,
                              half_embedded: np.ndarray, amplitude: float) -> np.ndarray:
    if _numeric_module.has_c_numeric_kernel():
        h, w = base.shape[:2]
        raw = _numeric_module._C_NUMERIC.compose_downscale_robust(
            base.tobytes(), half_base.tobytes(), half_embedded.tobytes(),
            w, h, float(amplitude))
        return np.frombuffer(raw, dtype=np.uint8).reshape(h, w, 4).copy()
    delta = (half_embedded.astype(np.float64) - half_base.astype(np.float64)) * amplitude
    delta_up = _bilinear2_fallback(delta)
    height, width = base.shape[:2]
    if delta_up.shape[0] != height or delta_up.shape[1] != width:
        # 宽高为奇数时 2× 上采样只覆盖前 (height/2*2, width/2*2) 区域，其余边缘保持 0 偏移。
        padded = np.zeros((height, width, 4), dtype=np.float64)
        padded[:delta_up.shape[0], :delta_up.shape[1], :] = delta_up
        delta_up = padded
    v = base.astype(np.float64) + delta_up
    return np.floor(np.clip(v, 0.0, 255.0) + 0.5).astype(np.uint8)


def _embed_downscale_robust(rgba: np.ndarray, payload_data: bytes,
                            opts: BlindWatermarkOptions,
                            frame_bits: int,
                            cancel: Optional[Callable[[], bool]] = None) -> np.ndarray:
    height, width = rgba.shape[:2]
    half_w, half_h = width // 2, height // 2
    if half_w < 1 or half_h < 1 or _block_count_for_size(half_w, half_h) < frame_bits:
        raise _error(ERR_IMAGE_TOO_SMALL,
                     "盲水印处理失败：downscale_robust 需要分辨率为最低要求的两倍（半分辨率仍需容纳完整帧）。")
    base, extreme = _prepare_downscale_base(rgba)
    half_base = _half_box(base)
    half_opts = replace(opts, downscale_robust=False)
    half_embedded_img = embed_image_data(create_image(half_base), payload_data, half_opts, cancel=cancel)
    half_embedded = np.asarray(half_embedded_img.convert("RGBA"), dtype=np.uint8)
    amplitude = BLIND_DOWNSCALE_AMPLIFY if extreme > BLIND_DOWNSCALE_EXTREME_FRACTION else 1.0
    return _compose_downscale_robust(base, half_base, half_embedded, amplitude)


def embed_image_data(image, payload_data: bytes,
                     opts: Optional[BlindWatermarkOptions] = None,
                     cancel: Optional[Callable[[], bool]] = None) -> Image.Image:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "盲水印生成失败：输入图像为空。")
    _check_cancel(cancel)
    rgba = load_image(image)
    _check_cancel(cancel)
    resolved = _resolve_options(opts)
    frame, frame_bits = _build_frame(payload_data, bool(resolved.frame_ecc))
    height, width = rgba.shape[:2]
    _validate_image_size(width, height, frame_bits)
    if resolved.downscale_robust:
        out = _embed_downscale_robust(rgba, payload_data, resolved, frame_bits, cancel=cancel)
        _check_cancel(cancel)
        return create_image(out)
    frame_bits_arr = _frame_to_bits(frame)
    wm_perm = build_watermark_permutation(resolved.password_watermark, frame_bits)
    shuffled = (frame_bits_arr[wm_perm] & 1).astype(np.uint8)
    out = _embed_bits_pixels(rgba, shuffled, frame_bits, True, resolved, cancel=cancel)
    _check_cancel(cancel)
    return create_image(out)


def embed_image(image, payload: str,
                opts: Optional[BlindWatermarkOptions] = None,
                cancel: Optional[Callable[[], bool]] = None) -> Image.Image:
    if not payload:
        raise _error(ERR_INVALID_PAYLOAD, "盲水印生成失败：载荷不能为空。")
    return embed_image_data(image, payload.encode("utf-8"), opts, cancel=cancel)


def create_blank_carrier_image(width: int = 0, height: int = 0) -> Image.Image:
    resolved_width = BLIND_DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = BLIND_DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or not _size_supported(resolved_width, resolved_height):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印载体生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。")
    return create_carrier_pixels(resolved_width, resolved_height, neutral=True)


def create_carrier_image_data(payload_data: bytes, width: int = 0, height: int = 0,
                              opts: Optional[BlindWatermarkOptions] = None,
                              cancel: Optional[Callable[[], bool]] = None) -> Image.Image:
    """按任意二进制载荷生成默认/指定尺寸的固定帧盲水印载体图。"""
    if not payload_data:
        raise _error(ERR_INVALID_PAYLOAD, "盲水印载体生成失败：载荷不能为空。")
    data = bytes(payload_data)
    resolved = _resolve_options(opts)
    _frame, frame_bits = _build_frame(data, bool(resolved.frame_ecc))
    resolved_width = BLIND_DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = BLIND_DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or not _size_supported(resolved_width, resolved_height):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印载体生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。")
    _validate_image_size(resolved_width, resolved_height, frame_bits)
    _check_cancel(cancel)
    carrier = create_carrier_pixels(resolved_width, resolved_height, neutral=False)
    _check_cancel(cancel)
    return embed_image_data(carrier, data, resolved, cancel=cancel)


def create_carrier_image(payload: str, width: int = 0, height: int = 0,
                         opts: Optional[BlindWatermarkOptions] = None,
                         cancel: Optional[Callable[[], bool]] = None) -> Image.Image:
    if not payload:
        raise _error(ERR_INVALID_PAYLOAD, "盲水印载体生成失败：载荷不能为空。")
    data = payload.encode("utf-8")
    resolved = _resolve_options(opts)
    _frame, frame_bits = _build_frame(data, bool(resolved.frame_ecc))
    resolved_width = BLIND_DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = BLIND_DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or not _size_supported(resolved_width, resolved_height):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印载体生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。")
    _validate_image_size(resolved_width, resolved_height, frame_bits)
    _check_cancel(cancel)
    carrier = create_carrier_pixels(resolved_width, resolved_height, neutral=False)
    _check_cancel(cancel)
    return embed_image_data(carrier, data, resolved, cancel=cancel)


def generate_png_data(payload: str, width: int = 0, height: int = 0,
                      opts: Optional[BlindWatermarkOptions] = None) -> bytes:
    img = create_carrier_image(payload, width, height, opts)
    return encode_image(img, "public.png", 1.0)


def write_png_data_to_file(payload: str, file_path: str, width: int = 0, height: int = 0,
                           opts: Optional[BlindWatermarkOptions] = None) -> None:
    if not file_path:
        raise _error(ERR_INVALID_ARGUMENT, "盲水印保存失败：输出路径为空。")
    data = generate_png_data(payload, width, height, opts)
    try:
        with open(file_path, "wb") as f:
            f.write(data)
    except OSError as exc:
        raise _error(ERR_IMAGE_WRITE, str(exc) or "盲水印文件写入失败。")


def extract(image, opts: Optional[BlindWatermarkOptions] = None,
            *, channel_adaptive: bool = False) -> Optional[BlindWatermarkResult]:
    """提取固定帧盲水印；``channel_adaptive=True`` 时在旧候选链失败后追加逐通道自适应候选。"""
    if image is None:
        raise _error(ERR_NIL_IMAGE, "盲水印提取失败：输入图像为空。")
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    _validate_image_size(width, height, BLIND_LEGACY_FRAME_BITS)
    return _decode_pixel_frame(rgba, resolved, channel_adaptive=channel_adaptive)


BLIND_CONFIDENCE_DEFAULT_LOW_THRESHOLD = 0.5


@dataclass
class BlindConfidenceMap:
    """逐 8×8 瓦片的水印解码一致度图（用于水印覆盖评估与局部篡改定位）。

    ``confidence[r, c]`` 为 0..1 的一致度：由该瓦片各通道的软投票值与该比特期望值
    （0→0.25、1→0.75）的偏差换算，1 表示完全一致，0 表示完全相反。
    """

    text: str
    payload_data: bytes
    frame_bits: int
    block_rows: int
    block_cols: int
    confidence: np.ndarray
    mean: float
    low_ratio: float
    low_threshold: float
    confidence_level: float

    def low_mask(self, threshold: Optional[float] = None) -> np.ndarray:
        """返回低于阈值的瓦片布尔掩码（形态 ``(block_rows, block_cols)``）。"""
        limit = self.low_threshold if threshold is None else float(threshold)
        return self.confidence < limit

    def tampered_regions(self, threshold: Optional[float] = None,
                         min_cells: int = 4, merge_gap: int = 2
                         ) -> list[tuple[int, int, int, int]]:
        """把低置信瓦片按 4 邻接连通域聚合为矩形框（瓦片坐标，半开区间 [r0, c0, r1, c1)）。

        先对低置信掩码做 ``merge_gap`` 格膨胀，使零散的低置信点合并为完整区域；
        仅返回面积不少于 ``min_cells`` 个瓦片的区域，按面积从大到小排序。
        """
        mask = self.low_mask(threshold)
        mask = np.asarray(mask, dtype=bool).copy()
        gap = max(0, int(merge_gap))
        if gap > 0 and mask.size:
            padded = np.pad(mask, gap, mode="constant", constant_values=False)
            merged = np.zeros_like(mask)
            rows_m, cols_m = mask.shape
            for dr in range(2 * gap + 1):
                for dc in range(2 * gap + 1):
                    merged |= padded[dr:dr + rows_m, dc:dc + cols_m]
            mask = merged
        rows, cols = mask.shape
        visited = np.zeros_like(mask, dtype=bool)
        regions: list[tuple[int, int, int, int, int]] = []
        for r in range(rows):
            for c in range(cols):
                if not mask[r, c] or visited[r, c]:
                    continue
                stack = [(r, c)]
                visited[r, c] = True
                r0 = r1 = r
                c0 = c1 = c
                cells = 0
                while stack:
                    cr, cc = stack.pop()
                    cells += 1
                    r0, r1 = min(r0, cr), max(r1, cr)
                    c0, c1 = min(c0, cc), max(c1, cc)
                    for dr, dc in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        nr, nc = cr + dr, cc + dc
                        if 0 <= nr < rows and 0 <= nc < cols and mask[nr, nc] and not visited[nr, nc]:
                            visited[nr, nc] = True
                            stack.append((nr, nc))
                if cells >= max(1, int(min_cells)):
                    regions.append((cells, r0, c0, r1 + 1, c1 + 1))
        regions.sort(key=lambda item: (-item[0], item[1], item[2]))
        return [(r0, c0, r1, c1) for _cells, r0, c0, r1, c1 in regions]

    def json_dict(self, threshold: Optional[float] = None,
                  min_cells: int = 4) -> dict:
        return {
            "text": self.text,
            "frame_bits": self.frame_bits,
            "block_rows": self.block_rows,
            "block_cols": self.block_cols,
            "mean_confidence": round(float(self.mean), 4),
            "low_ratio": round(float(self.low_ratio), 4),
            "low_threshold": round(float(self.low_threshold), 4),
            "confidence_level": round(float(self.confidence_level), 4),
            "tampered_regions": [list(box) for box in self.tampered_regions(threshold, min_cells)],
        }


def _confidence_frame_bit_candidates(payload_data: bytes, frame_bits: int) -> list[np.ndarray]:
    """根据已解码载荷重建候选帧比特串（v2 512-bit 与 v3 ECC 512-bit 可能共存，逐一比对）。"""
    candidates: list[np.ndarray] = []
    if frame_bits == BLIND_LEGACY_FRAME_BITS:
        try:
            frame, bits = _build_frame(payload_data, ecc=False)
        except QCWatermarkError:
            return candidates
        if bits == frame_bits and _parse_frame(frame, frame_bytes := frame_bits // 8) == payload_data:
            candidates.append(_frame_to_bits(frame))
        return candidates
    if frame_bits == BLIND_FRAME_BITS:
        if len(payload_data) <= BLIND_ECC_MAX_PAYLOAD_BYTES:
            try:
                frame, bits = _build_frame(payload_data, ecc=True)
            except QCWatermarkError:
                frame = b""
                bits = 0
            if bits == frame_bits and _parse_frame_ecc(frame) == payload_data:
                candidates.append(_frame_to_bits(frame))
        if len(payload_data) > BLIND_LEGACY_PAYLOAD_BYTES:
            try:
                frame, bits = _build_frame(payload_data, ecc=False)
            except QCWatermarkError:
                frame = b""
                bits = 0
            if bits == frame_bits and _parse_frame(frame, frame_bits // 8) == payload_data:
                candidates.append(_frame_to_bits(frame))
    return candidates


def _confidence_grid_for_frame(rgba: np.ndarray, opts: BlindWatermarkOptions,
                               frame_bits: int, frame_bits_arr: np.ndarray,
                               block_cols: int) -> Optional[np.ndarray]:
    values, indices, block_count = _accumulate_frame_votes(
        rgba, opts, frame_bits, raw_values=True)
    if indices.size == 0 or block_cols <= 0:
        return None
    multiplier, offset = prepare_bit_mapping(opts.password_image, frame_bits)
    perm = build_watermark_permutation(opts.password_watermark, frame_bits)
    bit_positions = perm[((indices * multiplier + offset) % frame_bits).astype(np.int64)]
    ideal = np.where(frame_bits_arr[bit_positions] > 0, 0.75, 0.25)
    agreement = np.clip(1.0 - np.abs(values - ideal[:, None]) * 2.0, 0.0, 1.0)
    tile_conf = agreement.mean(axis=1)
    block_rows = block_count // block_cols
    grid = np.zeros(block_rows * block_cols, dtype=np.float64)
    span = min(indices.size, grid.size)
    grid[indices[:span]] = tile_conf[:span]
    return grid.reshape(block_rows, block_cols)


def extract_confidence_map(image, opts: Optional[BlindWatermarkOptions] = None,
                           low_threshold: float = BLIND_CONFIDENCE_DEFAULT_LOW_THRESHOLD
                           ) -> Optional[BlindConfidenceMap]:
    """提取水印并生成逐 8×8 瓦片的解码一致度图；未检测到水印时返回 None。

    仅做统计输出，不改变嵌入位流与既有提取结果；可用于评估水印覆盖范围、
    定位被局部遮挡/篡改/覆盖贴图的区域（低置信连通域）。
    """
    if image is None:
        raise _error(ERR_NIL_IMAGE, "盲水印提取失败：输入图像为空。")
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    _validate_image_size(width, height, BLIND_LEGACY_FRAME_BITS)
    result = _decode_pixel_frame(rgba, resolved, also_luma=True, try_gains=True)
    if result is None:
        return None
    frame_bits = result.frame_bits or BLIND_LEGACY_FRAME_BITS
    candidates = _confidence_frame_bit_candidates(result.payload_data, frame_bits)
    if not candidates:
        return None
    padded_width = width + (width & 1)
    block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
    best_grid: Optional[np.ndarray] = None
    best_mean = -1.0
    for bits in candidates:
        grid = _confidence_grid_for_frame(rgba, resolved, frame_bits, bits, block_cols)
        if grid is None:
            continue
        grid_mean = float(grid.mean()) if grid.size else 0.0
        if grid_mean > best_mean:
            best_mean = grid_mean
            best_grid = grid
    if best_grid is None:
        return None
    best_grid = best_grid.astype(np.float32)
    low_mask = best_grid < float(low_threshold)
    return BlindConfidenceMap(
        text=result.text or "",
        payload_data=result.payload_data,
        frame_bits=frame_bits,
        block_rows=int(best_grid.shape[0]),
        block_cols=int(best_grid.shape[1]),
        confidence=best_grid,
        mean=float(best_grid.mean()) if best_grid.size else 0.0,
        low_ratio=float(low_mask.mean()) if best_grid.size else 0.0,
        low_threshold=float(low_threshold),
        confidence_level=float(result.confidence),
    )


def embed_bits(image, bit_bytes: Union[bytes, bytearray, np.ndarray],
               opts: Optional[BlindWatermarkOptions] = None) -> Image.Image:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "自由水印生成失败：输入图像为空。")
    if bit_bytes is None or len(bit_bytes) == 0:
        raise _error(ERR_INVALID_PAYLOAD, "自由水印生成失败：比特数组不能为空。")
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    if not _size_supported(rgba.shape[1], rgba.shape[0]):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    bits = (np.frombuffer(bytes(bit_bytes), dtype=np.uint8) if not isinstance(bit_bytes, np.ndarray)
            else bit_bytes.astype(np.uint8)) & 1
    out = _embed_raw_bits(rgba, bits, len(bits), resolved)
    return create_image(out)


def embed_raw_string(image, text: str,
                     opts: Optional[BlindWatermarkOptions] = None) -> Image.Image:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "自由水印生成失败：输入图像为空。")
    bits, bit_count = raw_bits_from_string(text)
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    if not _size_supported(rgba.shape[1], rgba.shape[0]):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    out = _embed_raw_bits(rgba, bits, bit_count, resolved)
    return create_image(out)


def embed_watermark_image(image, watermark_image,
                          opts: Optional[BlindWatermarkOptions] = None) -> Image.Image:
    if image is None or watermark_image is None:
        raise _error(ERR_NIL_IMAGE, "自由水印生成失败：载体图像或水印图片为空。")
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    wm_gray = load_gray_u8(watermark_image)
    if not _size_supported(wm_gray.shape[1], wm_gray.shape[0]):
        raise _error(ERR_INVALID_ARGUMENT, "水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    if not _size_supported(rgba.shape[1], rgba.shape[0]):
        raise _error(ERR_INVALID_ARGUMENT, "盲水印图像尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    bits = (wm_gray.reshape(-1) > 128).astype(np.uint8)
    bit_count = int(bits.size)
    out = _embed_raw_bits(rgba, bits, bit_count, resolved)
    return create_image(out)


def extract_raw_result(image, bit_count: int,
                       opts: Optional[BlindWatermarkOptions] = None) -> BlindWatermarkRawResult:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "自由水印提取失败：输入图像为空。")
    if bit_count <= 0:
        raise _error(ERR_INVALID_ARGUMENT, "自由水印提取失败：bitCount 必须大于 0。")
    rgba = load_image(image)
    return _extract_raw_result(rgba, int(bit_count), opts)


def extract_raw_string(image, bit_count: int,
                       opts: Optional[BlindWatermarkOptions] = None) -> str:
    result = extract_raw_result(image, bit_count, opts)
    if result.text is None:
        raise _error(ERR_INVALID_PAYLOAD, "自由水印提取失败：提取到的比特流不是合法 UTF-8 文本。")
    return result.text


def extract_raw_bits(image, bit_count: int,
                     opts: Optional[BlindWatermarkOptions] = None) -> bytes:
    result = extract_raw_result(image, bit_count, opts)
    return result.bits


def extract_watermark_image(image, width: int, height: int,
                            opts: Optional[BlindWatermarkOptions] = None) -> Image.Image:
    if width <= 0 or height <= 0:
        raise _error(ERR_INVALID_ARGUMENT, "自由水印提取失败：水印图片宽高必须大于 0。")
    result = extract_raw_result(image, width * height, opts)
    gray = clamp_pixel_c(np.asarray(result.averages, dtype=np.float64) * 255.0)
    gray = gray.reshape(height, width)
    return create_gray_image(gray)


def create_image_with_data(data: bytes) -> Image.Image:
    if not data:
        raise _error(ERR_INVALID_ARGUMENT, "图片读取失败：图片数据为空。")
    try:
        return create_image(load_image(data))
    except Exception as exc:
        raise _error(ERR_IMAGE_READ, f"图片读取失败：无法解析或解码图片数据。{exc}")


def create_image_with_contents_of_file(file_path: str) -> Image.Image:
    if not file_path:
        raise _error(ERR_INVALID_ARGUMENT, "图片读取失败：文件路径为空。")
    try:
        with open(file_path, "rb") as f:
            data = f.read()
    except OSError as exc:
        raise _error(ERR_IMAGE_READ, f"图片读取失败：无法打开 {file_path}。{exc}")
    return create_image_with_data(data)


def encode_image_data(image, type_identifier: str = "public.png", quality: float = 0.9) -> bytes:
    if image is None:
        raise _error(ERR_NIL_IMAGE, "图片编码失败：输入图像为空。")
    if type_identifier not in ("public.png", "public.jpeg"):
        raise _error(ERR_INVALID_ARGUMENT, "图片编码失败：仅支持 public.png 与 public.jpeg。")
    img = image if isinstance(image, Image.Image) else create_image(np.asarray(image, dtype=np.uint8))
    return encode_image(img, type_identifier, quality)


def write_image_to_file(image, file_path: str, quality: float = 0.9) -> None:
    if not file_path:
        raise _error(ERR_INVALID_ARGUMENT, "图片保存失败：输出路径为空。")
    if image is None:
        raise _error(ERR_NIL_IMAGE, "图片保存失败：输入图像为空。")
    img = image if isinstance(image, Image.Image) else create_image(np.asarray(image, dtype=np.uint8))
    try:
        save_image(img, file_path, quality)
    except Exception as exc:
        raise _error(ERR_IMAGE_WRITE, str(exc) or "图片文件写入失败。")


def extract_grid_values_internal(image, opts: Optional[BlindWatermarkOptions],
                                 block_index_stride: int, block_index_base: int):
    """对应 QCBlindWatermarkExtractGridValuesInternal；返回 (values, block_cols, block_rows)。

    values 为行优先 float64 数组，纯色填充块为 NaN。
    """
    if image is None or block_index_stride <= 0:
        return None
    resolved = _resolve_options(opts)
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    if not _size_supported(width, height):
        raise _error(ERR_INVALID_ARGUMENT, "水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
    padded_width = width + (width & 1)
    padded_height = height + (height & 1)
    block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
    block_rows = (padded_height // 2) // BLIND_BLOCK_SIZE
    values = np.full((block_rows, block_cols), np.nan, dtype=np.float64)
    channel_count = 1 if resolved.luma_only else BLIND_CHANNEL_COUNT
    column_tiles = math.ceil(width / 8)
    for bi in range(block_rows):
        y0 = bi * 8
        rows = min(8, height - y0)
        tile_rgba = np.zeros((column_tiles, 8, 8, 4), dtype=np.uint8)
        band = rgba[y0:y0 + rows]
        for bj in range(column_tiles):
            x0 = bj * 8
            cols = min(8, width - x0)
            tile_rgba[bj, :rows, :cols, :] = band[:, x0:x0 + cols, :]
        channels = _zero_out_of_bounds(_rgba_to_yuv_band(tile_rgba), rows, width)
        if block_cols == 0:
            continue
        valid = channels[:block_cols]
        c0 = valid[:, :, 0::2, 0::2].astype(np.float64)
        c1 = valid[:, :, 0::2, 1::2].astype(np.float64)
        c2 = valid[:, :, 1::2, 0::2].astype(np.float64)
        c3 = valid[:, :, 1::2, 1::2].astype(np.float64)
        ca = (0.5 * (c0 + c1 + c2 + c3)).astype(np.float32).astype(np.float64)
        block_indices = block_index_base + bi * block_index_stride + np.arange(block_cols, dtype=np.int64)
        if resolved.adaptive_strength:
            scales = _adaptive_strength_scale(valid[:, 0].astype(np.float64), resolved)
        else:
            scales = np.ones(block_cols, dtype=np.float64)
        for c in range(channel_count):
            blocks = ca[:, c]
            valid_mask = ~_block_is_uniform_fill(blocks)
            if np.any(valid_mask):
                vals = _extract_block_values(blocks[valid_mask], block_indices[valid_mask],
                                             resolved, scales[valid_mask])
                values[bi, valid_mask] = vals
    return values, block_cols, block_rows


class GridContext:
    """逐块网格提取上下文（对应 QCBlindWatermarkGridContextCreate）。"""

    def __init__(self, image, opts: Optional[BlindWatermarkOptions]):
        resolved = _resolve_options(opts)
        if not resolved.luma_only:
            raise _error(ERR_INVALID_ARGUMENT, "网格提取上下文仅支持 lumaOnly = True。")
        rgba = load_image(image)
        height, width = rgba.shape[:2]
        if not _size_supported(width, height):
            raise _error(ERR_INVALID_ARGUMENT, "水印图片尺寸非法：宽高需在 1..16384 且总像素不超过 200,000,000。")
        self.options = resolved
        padded_width = width + (width & 1)
        padded_height = height + (height & 1)
        self.block_cols = (padded_width // 2) // BLIND_BLOCK_SIZE
        self.block_rows = (padded_height // 2) // BLIND_BLOCK_SIZE
        count = self.block_rows * self.block_cols
        self.coefs = np.zeros((count, 4, 4), dtype=np.float64)
        self.scales = np.ones(count, dtype=np.float64)
        self.valid = np.zeros(count, dtype=bool)
        if count == 0:
            return
        # 一次把整图亮度平面按 8×8 分块，避免逐行 Python 循环；算术顺序与原逐块实现一致。
        eff_w = self.block_cols * 8
        eff_h = self.block_rows * 8
        work = np.zeros((eff_h, eff_w, 4), dtype=np.uint8)
        copy_h = min(height, eff_h)
        copy_w = min(width, eff_w)
        work[:copy_h, :copy_w, :] = rgba[:copy_h, :copy_w, :]
        r = work[:, :, 0].astype(np.float64)
        g = work[:, :, 1].astype(np.float64)
        b = work[:, :, 2].astype(np.float64)
        y32 = (0.299 * r + 0.587 * g + 0.114 * b).astype(np.float32)
        y = y32.reshape(self.block_rows, 8, self.block_cols, 8)
        c0 = y[:, 0::2, :, 0::2].astype(np.float64)
        c1 = y[:, 0::2, :, 1::2].astype(np.float64)
        c2 = y[:, 1::2, :, 0::2].astype(np.float64)
        c3 = y[:, 1::2, :, 1::2].astype(np.float64)
        ca = (0.5 * (c0 + c1 + c2 + c3)).astype(np.float32).astype(np.float64)
        ca = np.transpose(ca, (0, 2, 1, 3)).reshape(count, 4, 4)
        ok = ~_block_is_uniform_fill(ca)
        if not np.any(ok):
            return
        self.coefs[ok] = dct4_forward(ca[ok])
        if resolved.adaptive_strength:
            tiles = np.transpose(y, (0, 2, 1, 3)).reshape(count, 8, 8).astype(np.float64)
            scales = _adaptive_strength_scale(tiles, resolved)
            self.scales[ok] = scales[ok]
        self.valid[ok] = True

    def block_is_valid(self, bi: int, bj: int) -> bool:
        if bi < 0 or bj < 0 or bi >= self.block_rows or bj >= self.block_cols:
            return False
        return bool(self.valid[bi * self.block_cols + bj])

    def evaluate_block(self, bi: int, bj: int, virtual_block_index: int) -> float:
        if bi < 0 or bj < 0 or bi >= self.block_rows or bj >= self.block_cols:
            return float("nan")
        index = bi * self.block_cols + bj
        if not self.valid[index]:
            return float("nan")
        coef = self.coefs[index].reshape(16)
        if self.options.fast_mode:
            shuffled = coef.reshape(4, 4)
        else:
            perm = build_block_permutation(self.options.password_image, int(virtual_block_index))
            shuffled = coef[perm].reshape(4, 4)
        sigma = singular_values4_batch(shuffled)
        scale = self.scales[index]
        d1 = self.options.d1 * scale
        d2 = self.options.d2 * scale
        value = float(demodulate_sigma(np.array([sigma[0]]), d1)[0])
        if not self.options.fast_mode and d2 > 0.0:
            second = float(demodulate_sigma(np.array([sigma[1]]), d2)[0])
            value = (value * 3.0 + second) / 4.0
        return float(np.clip(value, 0.0, 1.0))

    def evaluate_blocks(self, block_indices: np.ndarray, virtual_indices: np.ndarray) -> np.ndarray:
        """批量评估指定分块在给定虚拟分块序号下的软投票值；无效或越界返回 NaN。"""
        block_indices = np.asarray(block_indices, dtype=np.int64).reshape(-1)
        virtual_indices = np.asarray(virtual_indices, dtype=np.int64).reshape(-1)
        n = int(block_indices.size)
        out = np.full(n, np.nan, dtype=np.float64)
        if n == 0:
            return out
        in_range = (block_indices >= 0) & (block_indices < self.valid.size)
        valid = np.zeros(n, dtype=bool)
        valid[in_range] = self.valid[block_indices[in_range]]
        if not np.any(valid):
            return out
        idx = block_indices[valid]
        coefs = self.coefs[idx].reshape(-1, 16)
        if self.options.fast_mode:
            shuffled = coefs.reshape(-1, 4, 4)
        else:
            perms = build_block_permutations(self.options.password_image, virtual_indices[valid])
            shuffled = np.take_along_axis(coefs, perms, axis=1).reshape(-1, 4, 4)
        sigma = singular_values4_batch(shuffled)
        scales = self.scales[idx]
        d1 = self.options.d1 * scales
        d2 = self.options.d2 * scales
        value = demodulate_sigma(sigma[:, 0], d1)
        if not self.options.fast_mode and np.any(d2 > 0.0):
            second = demodulate_sigma(sigma[:, 1], np.where(d2 > 0.0, d2, 1.0))
            value = np.where(d2 > 0.0, (value * 3.0 + second) / 4.0, value)
        out[valid] = np.clip(value, 0.0, 1.0)
        return out
