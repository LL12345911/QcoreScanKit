"""隐藏式图片数字水印（QCWatermark 的 Python 对齐实现）。

包含：标准 8×8 DCT 中频差分、抗攻击盲水印固定帧、高鲁棒核心重复帧、扩展自由水印、紧凑 JSON 载荷裁剪。
"""

from __future__ import annotations

import hashlib
import json
import math
import threading
import time
from collections import OrderedDict
from dataclasses import dataclass
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

import numpy as np
from PIL import Image

from . import blind
from . import _carrier
from ._image import (
    create_image,
    encode_image,
    load_image,
    resize_rgba_bilinear,
    rotate_quarter_rgba,
)
from ._numeric import DCT8, clamp_pixel_lrint, dct8_forward, dct8_inverse, gcd_u32
from .errors import (
    ATTACK_ERROR_DOMAIN,
    ERR_CANCELLED,
    ERR_IMAGE_TOO_SMALL,
    ERR_INVALID_ARGUMENT,
    ERR_INVALID_PAYLOAD,
    ERR_NIL_IMAGE,
    ERR_NOT_DETECTED,
    BlindWatermarkOptions,
    BlindWatermarkRawResult,
    QCWatermarkError,
    WATERMARK_ERROR_DOMAIN,
    WatermarkOptions,
    WatermarkResult,
)
from .reed_solomon import decode_block as rs_decode_block, encode_block as rs_encode_block

# ---------------------------------------------------------------------------
# 提取进度与取消（线程局部上下文，避免改动全部内部函数签名）
# ---------------------------------------------------------------------------

ProgressCallback = Callable[[str, float], None]
CancelCheck = Callable[[], bool]
_progress_ctx = threading.local()

# ---------------------------------------------------------------------------
# 提取结果缓存（相同像素 + 相同开关的结果复用；带进度/取消/时间预算调用时不走缓存）
# ---------------------------------------------------------------------------

EXTRACT_CACHE_MAX_ENTRIES = 16
_EXTRACT_CACHE: "OrderedDict[tuple, Any]" = OrderedDict()
_EXTRACT_CACHE_LOCK = threading.Lock()
_EXTRACT_CACHE_MISS = object()


def clear_extract_cache() -> None:
    """清空提取结果缓存（测试或修改内部默认参数后可调用）。"""
    with _EXTRACT_CACHE_LOCK:
        _EXTRACT_CACHE.clear()


def _cache_lookup(key: tuple) -> Any:
    with _EXTRACT_CACHE_LOCK:
        if key in _EXTRACT_CACHE:
            value = _EXTRACT_CACHE[key]
            _EXTRACT_CACHE.move_to_end(key)
            return value
    return _EXTRACT_CACHE_MISS


def _cache_store(key: tuple, value: Any) -> None:
    with _EXTRACT_CACHE_LOCK:
        _EXTRACT_CACHE[key] = value
        _EXTRACT_CACHE.move_to_end(key)
        while len(_EXTRACT_CACHE) > EXTRACT_CACHE_MAX_ENTRIES:
            _EXTRACT_CACHE.popitem(last=False)


class _ProgressState:
    """单次 extract() 调用的进度/取消/时间预算状态。"""

    __slots__ = ("callback", "cancel", "cancelled", "deadline")

    def __init__(self, callback: Optional[ProgressCallback], cancel: Optional[CancelCheck],
                 deadline: Optional[float] = None) -> None:
        self.callback = callback
        self.cancel = cancel
        self.cancelled = False
        self.deadline = deadline


def _report_progress(stage: str, fraction: float) -> None:
    """向当前线程的进度回调报告阶段；回调异常不中断提取。"""
    state = getattr(_progress_ctx, "state", None)
    if state is None or state.callback is None:
        return
    try:
        state.callback(stage, max(0.0, min(1.0, float(fraction))))
    except Exception:  # noqa: BLE001
        pass


def _is_cancelled() -> bool:
    """检查调用方是否请求取消或已超出时间预算；只返回 True 不抛异常。

    deadline 为 time.monotonic() 绝对秒值；到达后与主动取消同样在阶段边界短路返回 None。
    """
    state = getattr(_progress_ctx, "state", None)
    if state is None:
        return False
    if state.cancelled:
        return True
    if state.deadline is not None and time.monotonic() >= state.deadline:
        state.cancelled = True
        return True
    if state.cancel is None:
        return False
    try:
        if state.cancel():
            state.cancelled = True
    except Exception:  # noqa: BLE001
        pass
    return state.cancelled


def _check_cancel(cancel: Optional[CancelCheck]) -> None:
    """嵌入/载体生成路径的协作式取消检查；命中抛出 ERR_CANCELLED。"""
    if cancel is None:
        return
    try:
        cancelled = bool(cancel())
    except Exception:  # noqa: BLE001
        cancelled = False
    if cancelled:
        raise _error(ERR_CANCELLED, "任务已取消")

MAX_PAYLOAD_BYTES = 58
DEFAULT_CARRIER_SIZE = 600
LEGACY_MAX_PAYLOAD_BYTES = 26
CORE_ROBUST_MAX_PAYLOAD_BYTES = 120
ALGO_DCT = 0
ALGO_BLIND = 1


@dataclass
class WatermarkLayer:
    """多水印叠加中的单层定义：payload + 算法（0 标准 DCT / 1 抗攻击盲水印）。"""

    payload: str
    algorithm: int = ALGO_DCT

BLOCK_SIZE = 8
LEGACY_FRAME_BITS = 256
LEGACY_FRAME_BYTES = 32
LEGACY_PAYLOAD_BYTES = 26
LEGACY_CRC_INDEX = 30
FRAME_BITS = 512
FRAME_BYTES = 64
PAYLOAD_BYTES = 58
CRC_INDEX = 62
HEADER_BYTES = 4

EXTENDED_VERSION = 4
EXTENDED_INTERLEAVED_VERSION = 5
EXTENDED_LEGACY_VERSION = 3
CORE_VERSION = 6
CORE_DATA_BYTES = 127
CORE_PARITY_BYTES = 128
CORE_ENCODED_BYTES = 255
CORE_ENCODED_BITS = 2040
CORE_HEADER_BYTES = 7
CORE_MAX_PAYLOAD_BYTES = 120
EXTENDED_HEADER_BYTES = 7
EXTENDED_MAX_PAYLOAD_LIMIT = 65535
CORE_MIN_BLOCKS = 2041
EXTENDED_PARITY_BYTES = 32
EXTENDED_PARITY_MAX = 128
EXTENDED_PARITY_MIN = 32
EXTENDED_BLIND_STRENGTH = 28.0
EXTENDED_LEGACY_BLIND_STRENGTH = 56.0

# 标准 DCT 提取回退搜索的总分块处理预算，避免大尺寸非水印图片长时间占用后台线程。
# 与 iOS 端 QCWatermarkDCTBlockBudgetInternal 对齐。
DCT_BLOCK_BUDGET = 350000

# 标准 DCT 等比缩放回退候选档位（覆盖截图/转发造成的常见缩放）。
# 与 iOS 端 QCWatermarkDCTFallbackScalesInternal 逐项对齐。
DCT_FALLBACK_SCALES = (0.5, 0.625, 0.6666666666666666, 0.75, 0.8, 0.875,
                       1.25, 1.3333333333333333, 1.5, 1.6666666666666667, 2.0)
BLIND_IMAGE_MAX_SIDE = 16384
BLIND_IMAGE_MAX_PIXELS = 200000000

MAGIC0 = 0x51
MAGIC1 = 0x57
VERSION_LEGACY = 1
VERSION = 2

DEFAULT_FIELD_DROP_ORDER = [
    "extra", "remark", "appBuildNumber", "timeZone", "locale",
    "userName", "realName", "companyName", "device",
    "nameFlag", "image", "objectKey",
]


def _error(code: int, message: str) -> QCWatermarkError:
    return QCWatermarkError(code, message, WATERMARK_ERROR_DOMAIN)


def default_options() -> WatermarkOptions:
    return WatermarkOptions()


def _resolve_options(opts: Optional[WatermarkOptions]) -> Tuple[float, int, bool]:
    resolved = opts if opts is not None else default_options()
    if not math.isfinite(resolved.strength) or resolved.strength < 8.0 or resolved.strength > 64.0:
        raise _error(ERR_INVALID_ARGUMENT, "水印生成失败：strength 需在 8..64。")
    if resolved.algorithm not in (ALGO_DCT, ALGO_BLIND):
        raise _error(ERR_INVALID_ARGUMENT, "水印生成失败：algorithm 仅支持标准 DCT（0）或抗攻击盲水印（1）。")
    return resolved.strength, resolved.algorithm, bool(resolved.luma_only)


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


# ---------------------------------------------------------------------------
# 标准帧（version 1/2）
# ---------------------------------------------------------------------------

def _build_frame(payload: str) -> Tuple[bytes, int]:
    if not isinstance(payload, str) or not payload:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 不能为空。")
    data = payload.encode("utf-8")
    if not data:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 不能为空。")
    if len(data) > PAYLOAD_BYTES:
        raise _error(ERR_INVALID_PAYLOAD,
                     f"水印生成失败：当前文本 UTF-8 长度为 {len(data)} 字节，超过上限 {PAYLOAD_BYTES} 字节（中文约 19 字），请缩短文本。")
    legacy = len(data) <= LEGACY_PAYLOAD_BYTES
    frame_bytes = LEGACY_FRAME_BYTES if legacy else FRAME_BYTES
    frame_bits = LEGACY_FRAME_BITS if legacy else FRAME_BITS
    crc_index = frame_bytes - 2
    frame = bytearray(frame_bytes)
    frame[0] = MAGIC0
    frame[1] = MAGIC1
    frame[2] = VERSION_LEGACY if legacy else VERSION
    frame[3] = len(data)
    frame[4:4 + len(data)] = data
    crc = _crc16(bytes(frame[:crc_index]))
    frame[crc_index] = (crc >> 8) & 0xFF
    frame[crc_index + 1] = crc & 0xFF
    return bytes(frame), frame_bits


def _parse_frame(frame: bytes, frame_bytes: int) -> Optional[str]:
    if frame_bytes == LEGACY_FRAME_BYTES:
        expected_version, max_payload, crc_index = VERSION_LEGACY, LEGACY_PAYLOAD_BYTES, LEGACY_CRC_INDEX
    elif frame_bytes == FRAME_BYTES:
        expected_version, max_payload, crc_index = VERSION, PAYLOAD_BYTES, CRC_INDEX
    else:
        return None
    if frame is None or len(frame) < frame_bytes:
        return None
    if frame[0] != MAGIC0 or frame[1] != MAGIC1 or frame[2] != expected_version:
        return None
    length = frame[3]
    if length <= 0 or length > max_payload:
        return None
    expected = (frame[crc_index] << 8) | frame[crc_index + 1]
    if _crc16(frame[:crc_index]) != expected:
        return None
    try:
        text = frame[4:4 + length].decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return None
    return text if text else None


def _validate_size(width: int, height: int, required_bits: int) -> None:
    if width == 0 or height == 0:
        raise _error(ERR_INVALID_ARGUMENT, "水印处理失败：图像尺寸不能为 0。")
    cols = width // BLOCK_SIZE
    rows = height // BLOCK_SIZE
    if cols * rows < required_bits:
        if required_bits > LEGACY_FRAME_BITS:
            raise _error(ERR_IMAGE_TOO_SMALL, "水印处理失败：扩容水印（27..58 字节）至少需要 192×192 像素（512 个 8×8 分块）。")
        raise _error(ERR_IMAGE_TOO_SMALL, "水印处理失败：图片至少需要 128×128 像素（256 个 8×8 分块）。")


# ---------------------------------------------------------------------------
# 抗攻击盲水印选项与扩展/核心帧
# ---------------------------------------------------------------------------

def _make_blind_options(strength: float) -> BlindWatermarkOptions:
    # 可见性优化：保持提取端量化规则不变，平滑区仅做最小必要改动，降低上传图片可见块痕。
    return BlindWatermarkOptions(d1=strength * 1.5, d2=strength * (5.0 / 6.0),
                                 visibility_optimized=True)


def _make_extended_blind_options(strength: float) -> BlindWatermarkOptions:
    opts = _make_blind_options(strength)
    opts.luma_only = True
    opts.adaptive_strength = False
    # 扩展自由水印依赖较强的嵌入信号做裁剪/透视模板恢复，保持居中量化避免削弱恢复得分。
    opts.visibility_optimized = False
    return opts


def _blind_image_size_supported(width: int, height: int) -> bool:
    return (width > 0 and height > 0 and width <= BLIND_IMAGE_MAX_SIDE
            and height <= BLIND_IMAGE_MAX_SIDE and width * height <= BLIND_IMAGE_MAX_PIXELS)


def _blind_block_count(width: int, height: int) -> int:
    if width <= 0 or height <= 0:
        return 0
    padded_w = width + (width & 1)
    padded_h = height + (height & 1)
    return (padded_w // 8) * (padded_h // 8)


def _extended_capacity_bits(width: int, height: int) -> int:
    blocks = _blind_block_count(width, height)
    return blocks - 1 if blocks >= 2 else 0


def _extended_encoded_block_count_for_parity(capacity_bytes: int, parity_bytes: int) -> int:
    if capacity_bytes <= parity_bytes:
        return 0
    blocks = (capacity_bytes + 254) // 255
    if blocks == 0 or capacity_bytes <= blocks * parity_bytes:
        return 0
    return blocks


def _extended_encoded_block_count(capacity_bytes: int) -> int:
    return _extended_encoded_block_count_for_parity(capacity_bytes, EXTENDED_PARITY_BYTES)


def _extended_interleave_stride(encoded_bits: int) -> int:
    if encoded_bits <= 1:
        return 1
    stride = 6151 % encoded_bits
    if (stride & 1) == 0:
        stride += 1
    if stride >= encoded_bits:
        stride = 1
    attempts = 0
    while gcd_u32(stride, encoded_bits) != 1 and attempts < encoded_bits:
        stride += 2
        if stride >= encoded_bits:
            stride = 1
        attempts += 1
    return stride


def _select_extended_parity(full_bytes: int, payload_length: int) -> Optional[Tuple[int, int, int]]:
    required_frame_bytes = EXTENDED_HEADER_BYTES + payload_length
    parity = EXTENDED_PARITY_MAX
    while parity >= EXTENDED_PARITY_MIN:
        blocks = _extended_encoded_block_count_for_parity(full_bytes, parity)
        if blocks > 0:
            parity_total = blocks * parity
            if full_bytes > parity_total:
                data_bytes = full_bytes - parity_total
                if data_bytes >= required_frame_bytes and data_bytes > EXTENDED_HEADER_BYTES:
                    return parity, blocks, data_bytes
        parity -= 2
    return None


def extended_max_payload_bytes(width: int = 0, height: int = 0) -> int:
    resolved_width = DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or not _blind_image_size_supported(resolved_width, resolved_height):
        return 0
    capacity_bits = _extended_capacity_bits(resolved_width, resolved_height)
    full_bytes = capacity_bits // 8
    blocks = _extended_encoded_block_count(full_bytes)
    if blocks == 0:
        return 0
    data_bytes = full_bytes - blocks * EXTENDED_PARITY_BYTES
    if data_bytes <= EXTENDED_HEADER_BYTES:
        return 0
    max_payload = data_bytes - EXTENDED_HEADER_BYTES
    return min(max_payload, EXTENDED_MAX_PAYLOAD_LIMIT)


def recommended_payload_capacity(width: int = 0, height: int = 0) -> int:
    resolved_width = DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or not _blind_image_size_supported(resolved_width, resolved_height):
        return 0
    blocks = _blind_block_count(resolved_width, resolved_height)
    capacity_bits = _extended_capacity_bits(resolved_width, resolved_height)
    extended_max = extended_max_payload_bytes(resolved_width, resolved_height)
    fixed_max = 0
    if blocks >= 512:
        fixed_max = PAYLOAD_BYTES
    elif blocks >= 256:
        fixed_max = LEGACY_PAYLOAD_BYTES
    pixels = float(resolved_width) * float(resolved_height)
    if pixels < 2000000.0:
        if capacity_bits >= CORE_MIN_BLOCKS and extended_max > 0:
            return min(CORE_MAX_PAYLOAD_BYTES, extended_max)
        return min(CORE_MAX_PAYLOAD_BYTES, max(fixed_max, extended_max))
    return extended_max


def _build_core_bits(payload_data: bytes) -> bytes:
    length = len(payload_data)
    if length == 0 or length > CORE_MAX_PAYLOAD_BYTES:
        raise _error(ERR_INVALID_PAYLOAD, f"水印生成失败：核心重复帧载荷长度需在 1..{CORE_MAX_PAYLOAD_BYTES} 字节。")
    data = bytearray(CORE_DATA_BYTES)
    data[0] = MAGIC0
    data[1] = MAGIC1
    data[2] = CORE_VERSION
    data[3] = (length >> 8) & 0xFF
    data[4] = length & 0xFF
    data[5:5 + length] = payload_data
    crc = _crc16(bytes(data[:5 + length]))
    data[5 + length] = (crc >> 8) & 0xFF
    data[6 + length] = crc & 0xFF
    parity = rs_encode_block(bytes(data), CORE_PARITY_BYTES)
    bits = np.zeros(CORE_ENCODED_BITS, dtype=np.uint8)
    bits[:CORE_DATA_BYTES * 8] = np.unpackbits(np.frombuffer(bytes(data), dtype=np.uint8))
    bits[CORE_DATA_BYTES * 8:] = np.unpackbits(np.frombuffer(parity, dtype=np.uint8))
    return bits.tobytes()


def _parse_core_bits(bit_data: bytes | np.ndarray) -> Optional[str]:
    if bit_data is None or len(bit_data) < CORE_ENCODED_BITS:
        return None
    bits = np.frombuffer(bit_data, dtype=np.uint8) if not isinstance(bit_data, np.ndarray) else bit_data
    data_arr = np.packbits(bits[:CORE_DATA_BYTES * 8] & 1)
    parity_arr = np.packbits(bits[CORE_DATA_BYTES * 8:CORE_ENCODED_BITS] & 1)
    decoded = rs_decode_block(data_arr.tobytes(), parity_arr.tobytes(), CORE_PARITY_BYTES)
    if decoded is None:
        return None
    data = decoded
    if data[0] != MAGIC0 or data[1] != MAGIC1 or data[2] != CORE_VERSION:
        return None
    length = (data[3] << 8) | data[4]
    if length == 0 or length > CORE_MAX_PAYLOAD_BYTES or length + 7 > CORE_DATA_BYTES:
        return None
    expected = (data[5 + length] << 8) | data[6 + length]
    if _crc16(data[:5 + length]) != expected:
        return None
    try:
        text = data[5:5 + length].decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return None
    return text if text else None


def _parse_core_candidates(raw: Optional[BlindWatermarkRawResult]) -> Optional[str]:
    if raw is None or raw.bits is None:
        return None
    text = _parse_core_bits(raw.bits)
    if text:
        return text
    thresholds = (0.5, 0.45, 0.55, 0.4, 0.6, 0.35, 0.65)
    for values in (raw.averages, raw.weighted_averages):
        if not values or len(values) < CORE_ENCODED_BITS:
            continue
        arr = np.asarray(values, dtype=np.float64)
        for threshold in thresholds:
            bits = (arr > threshold).astype(np.uint8)
            text = _parse_core_bits(bits)
            if text:
                return text
    return None


def _decode_core_vote_values(values: Optional[Sequence[float]], block_count: int) -> Optional[WatermarkResult]:
    if values is None:
        return None
    arr = np.asarray(values, dtype=np.float64).reshape(-1)
    if arr.size < CORE_ENCODED_BITS:
        return None
    thresholds = (0.5, 0.48, 0.52, 0.45, 0.55, 0.42, 0.58, 0.4, 0.6, 0.38, 0.62, 0.35, 0.65)
    for threshold in thresholds:
        bits = (arr > threshold).astype(np.uint8)
        text = _parse_core_bits(bits)
        if not text:
            continue
        ideal = bits.astype(np.float64)
        agree = np.clip(1.0 - np.abs(arr - ideal), 0.0, 1.0)
        confidence = float(np.mean(agree))
        return WatermarkResult(text=text, confidence=confidence, block_count=block_count,
                               algorithm=ALGO_BLIND, frame_bits=CORE_ENCODED_BITS, extended=True)
    return None


def extract_core_from_vote_averages(averages: Optional[Sequence[float]],
                                    weighted_averages: Optional[Sequence[float]],
                                    block_count: int) -> Optional[WatermarkResult]:
    result = _decode_core_vote_values(averages, block_count)
    if result is None:
        result = _decode_core_vote_values(weighted_averages, block_count)
    return result


def _extract_core_robust(rgba: np.ndarray) -> Optional[WatermarkResult]:
    height, width = rgba.shape[:2]
    capacity_bits = _extended_capacity_bits(width, height)
    if capacity_bits < CORE_ENCODED_BITS:
        return None
    strong = _make_extended_blind_options(EXTENDED_BLIND_STRENGTH)
    for turns in range(4):
        candidate = rotate_quarter_rgba(rgba, turns) if turns else rgba
        try:
            raw = blind._extract_raw_result(candidate, CORE_ENCODED_BITS, strong)
        except QCWatermarkError:
            continue
        text = _parse_core_candidates(raw)
        if text:
            return WatermarkResult(text=text, confidence=raw.confidence, block_count=raw.block_count,
                                   algorithm=ALGO_BLIND, frame_bits=CORE_ENCODED_BITS, extended=True)
    return None


def _build_extended_bits(payload_data: bytes, capacity_bits: int) -> Tuple[np.ndarray, int]:
    length = len(payload_data)
    full_bytes = capacity_bits // 8
    legacy_blocks = _extended_encoded_block_count(full_bytes)
    legacy_data_bytes = full_bytes - legacy_blocks * EXTENDED_PARITY_BYTES if legacy_blocks > 0 else 0
    capacity_payload_bytes = legacy_data_bytes - EXTENDED_HEADER_BYTES if legacy_data_bytes > EXTENDED_HEADER_BYTES else 0
    max_payload_bytes = min(capacity_payload_bytes, EXTENDED_MAX_PAYLOAD_LIMIT)
    if length == 0 or length > max_payload_bytes:
        raise _error(ERR_INVALID_PAYLOAD,
                     f"水印生成失败：当前文本 UTF-8 长度为 {length} 字节，超过当前载体扩展模式上限 {max_payload_bytes} 字节，请缩短文本或增大载体尺寸。")
    selected = _select_extended_parity(full_bytes, length)
    if selected is None:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：当前载体容量不足以容纳扩展水印帧。")
    parity_bytes, blocks, data_bytes = selected
    interleaved = parity_bytes > EXTENDED_PARITY_BYTES
    version = EXTENDED_INTERLEAVED_VERSION if interleaved else EXTENDED_VERSION
    frame_bytes = EXTENDED_HEADER_BYTES + length
    raw = bytearray(data_bytes)
    raw[0] = MAGIC0
    raw[1] = MAGIC1
    raw[2] = version
    raw[3] = (length >> 8) & 0xFF
    raw[4] = length & 0xFF
    raw[5:5 + length] = payload_data
    crc = _crc16(bytes(raw[:5 + length]))
    raw[5 + length] = (crc >> 8) & 0xFF
    raw[6 + length] = crc & 0xFF

    max_block_data_bytes = 255 - parity_bytes
    encoded = bytearray(full_bytes)
    data_offset = 0
    encoded_offset = 0
    for _block in range(blocks):
        remaining = data_bytes - data_offset
        block_data_bytes = min(remaining, max_block_data_bytes)
        if block_data_bytes > 0:
            source = bytes(raw[data_offset:data_offset + block_data_bytes])
            encoded[encoded_offset:encoded_offset + block_data_bytes] = source
            parity = rs_encode_block(source, parity_bytes)
            encoded[encoded_offset + block_data_bytes:encoded_offset + block_data_bytes + parity_bytes] = parity
        data_offset += block_data_bytes
        encoded_offset += block_data_bytes + parity_bytes

    encoded_bits = full_bytes * 8
    bits = np.zeros(capacity_bits, dtype=np.uint8)
    if interleaved:
        stride = _extended_interleave_stride(encoded_bits)
        for i in range(min(encoded_bits, capacity_bits)):
            position = (i * stride) % encoded_bits
            bits[position] = (encoded[i // 8] >> (7 - (i % 8))) & 1
    else:
        for i in range(min(encoded_bits, capacity_bits)):
            bits[i] = (encoded[i // 8] >> (7 - (i % 8))) & 1
    return bits, frame_bytes * 8


def _read_encoded_byte(bits: np.ndarray, byte_index: int, stride: int, encoded_bits: int) -> int:
    if stride == 0 or encoded_bits == 0:
        start = byte_index * 8
        value = 0
        for i in range(8):
            value = (value << 1) | (int(bits[start + i]) & 1)
        return value
    value = 0
    for i in range(8):
        encoded_index = byte_index * 8 + i
        position = (encoded_index * stride) % encoded_bits
        value = (value << 1) | (int(bits[position]) & 1)
    return value


def _parse_extended_rs_bits(bit_data: bytes | np.ndarray, capacity_bits: int, parity_bytes: int,
                            expected_version: int, interleaved: bool) -> Optional[Tuple[str, int]]:
    if bit_data is None or len(bit_data) < capacity_bits:
        return None
    bits = np.frombuffer(bit_data, dtype=np.uint8) if not isinstance(bit_data, np.ndarray) else bit_data
    full_bytes = capacity_bits // 8
    blocks = _extended_encoded_block_count_for_parity(full_bytes, parity_bytes)
    if blocks == 0:
        return None
    parity_total = blocks * parity_bytes
    if full_bytes <= parity_total:
        return None
    data_bytes = full_bytes - parity_total
    if data_bytes <= EXTENDED_HEADER_BYTES:
        return None
    max_block_data_bytes = 255 - parity_bytes
    encoded_bits = full_bytes * 8
    stride = _extended_interleave_stride(encoded_bits) if interleaved else 0
    raw = bytearray(data_bytes)
    data_offset = 0
    encoded_offset = 0
    for block in range(blocks):
        remaining = data_bytes - data_offset
        block_data_bytes = min(remaining, max_block_data_bytes)
        if block_data_bytes == 0:
            encoded_offset += parity_bytes
            continue
        block_data = bytearray(block_data_bytes)
        for i in range(block_data_bytes):
            block_data[i] = _read_encoded_byte(bits, encoded_offset + i, stride, encoded_bits)
        parity = bytearray(parity_bytes)
        for i in range(parity_bytes):
            parity[i] = _read_encoded_byte(bits, encoded_offset + block_data_bytes + i, stride, encoded_bits)
        decoded = rs_decode_block(bytes(block_data), bytes(parity), parity_bytes)
        if decoded is None:
            return None
        raw[data_offset:data_offset + block_data_bytes] = decoded
        if block == 0:
            if raw[0] != MAGIC0 or raw[1] != MAGIC1 or raw[2] != expected_version:
                return None
            early_length = (raw[3] << 8) | raw[4]
            if early_length == 0 or early_length > data_bytes - EXTENDED_HEADER_BYTES:
                return None
        data_offset += block_data_bytes
        encoded_offset += block_data_bytes + parity_bytes
    if raw[0] != MAGIC0 or raw[1] != MAGIC1 or raw[2] != expected_version:
        return None
    payload_length = (raw[3] << 8) | raw[4]
    max_payload = data_bytes - EXTENDED_HEADER_BYTES
    if payload_length == 0 or payload_length > max_payload:
        return None
    frame_bytes = EXTENDED_HEADER_BYTES + payload_length
    expected_crc = (raw[frame_bytes - 2] << 8) | raw[frame_bytes - 1]
    if _crc16(bytes(raw[:frame_bytes - 2])) != expected_crc:
        return None
    try:
        text = bytes(raw[5:5 + payload_length]).decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return None
    if not text:
        return None
    return text, frame_bytes * 8


def _parse_legacy_extended_bits(bit_data: bytes | np.ndarray, capacity_bits: int) -> Optional[Tuple[str, int]]:
    if bit_data is None or len(bit_data) < capacity_bits:
        return None
    bits = np.frombuffer(bit_data, dtype=np.uint8) if not isinstance(bit_data, np.ndarray) else bit_data
    full_bytes = capacity_bits // 8
    if full_bytes <= EXTENDED_HEADER_BYTES:
        return None
    magic0 = _read_encoded_byte(bits, 0, 0, 0)
    magic1 = _read_encoded_byte(bits, 1, 0, 0)
    version = _read_encoded_byte(bits, 2, 0, 0)
    if magic0 != MAGIC0 or magic1 != MAGIC1 or version != EXTENDED_LEGACY_VERSION:
        return None
    payload_length = (_read_encoded_byte(bits, 3, 0, 0) << 8) | _read_encoded_byte(bits, 4, 0, 0)
    max_payload = full_bytes - EXTENDED_HEADER_BYTES
    if payload_length == 0 or payload_length > max_payload:
        return None
    frame_bytes = EXTENDED_HEADER_BYTES + payload_length
    frame = bytes(_read_encoded_byte(bits, i, 0, 0) for i in range(frame_bytes))
    expected_crc = (frame[frame_bytes - 2] << 8) | frame[frame_bytes - 1]
    if _crc16(frame[:frame_bytes - 2]) != expected_crc:
        return None
    try:
        text = frame[5:5 + payload_length].decode("utf-8", errors="strict")
    except UnicodeDecodeError:
        return None
    if not text:
        return None
    return text, frame_bytes * 8


def _precheck_extended_header(bit_data, capacity_bits: int, interleaved: bool) -> bool:
    """快速筛选：扩展帧头三字节必须为 QW + 版本(3/4/5)，避免对无关图像逐档位跑 RS 解码。"""
    if bit_data is None or len(bit_data) < 24:
        return False
    bits = np.frombuffer(bit_data, dtype=np.uint8) if not isinstance(bit_data, np.ndarray) else bit_data
    full_bytes = capacity_bits // 8
    encoded_bits = full_bytes * 8
    if encoded_bits <= 0:
        return False
    stride = _extended_interleave_stride(encoded_bits) if interleaved else 0
    b0 = _read_encoded_byte(bits, 0, stride, encoded_bits)
    b1 = _read_encoded_byte(bits, 1, stride, encoded_bits)
    b2 = _read_encoded_byte(bits, 2, stride, encoded_bits)
    return b0 == MAGIC0 and b1 == MAGIC1 and b2 in (
        EXTENDED_LEGACY_VERSION, EXTENDED_VERSION, EXTENDED_INTERLEAVED_VERSION)


def _parse_extended_bits(bit_data: bytes | np.ndarray, capacity_bits: int) -> Optional[Tuple[str, int]]:
    full_bytes = capacity_bits // 8
    if _precheck_extended_header(bit_data, capacity_bits, True):
        parity = EXTENDED_PARITY_MAX
        while parity > EXTENDED_PARITY_MIN:
            blocks = _extended_encoded_block_count_for_parity(full_bytes, parity)
            if blocks != 0 and full_bytes > blocks * parity:
                data_bytes = full_bytes - blocks * parity
                if data_bytes > EXTENDED_HEADER_BYTES:
                    result = _parse_extended_rs_bits(bit_data, capacity_bits, parity,
                                                     EXTENDED_INTERLEAVED_VERSION, True)
                    if result is not None:
                        return result
            parity -= 2
    if _precheck_extended_header(bit_data, capacity_bits, False):
        result = _parse_extended_rs_bits(bit_data, capacity_bits, EXTENDED_PARITY_BYTES, EXTENDED_VERSION, False)
        if result is not None:
            return result
    return _parse_legacy_extended_bits(bit_data, capacity_bits)


def _parse_extended_candidates(raw: Optional[BlindWatermarkRawResult], capacity_bits: int) -> Optional[Tuple[str, int]]:
    if raw is not None:
        result = _parse_extended_bits(raw.bits, capacity_bits)
        if result is not None:
            return result
    if raw is None or not raw.averages or len(raw.averages) < capacity_bits:
        return None
    thresholds = (0.5, 0.45, 0.55, 0.4, 0.6, 0.35, 0.65)
    avg = np.asarray(raw.averages, dtype=np.float64)
    for threshold in thresholds:
        candidate = (avg > threshold).astype(np.uint8)
        result = _parse_extended_bits(candidate, capacity_bits)
        if result is not None:
            return result
    weighted = raw.weighted_averages
    if weighted and len(weighted) >= capacity_bits:
        w = np.asarray(weighted, dtype=np.float64)
        for threshold in thresholds:
            candidate = (w > threshold).astype(np.uint8)
            result = _parse_extended_bits(candidate, capacity_bits)
            if result is not None:
                return result
    return None


# ---------------------------------------------------------------------------
# 紧凑 JSON 与核心字段裁剪
# ---------------------------------------------------------------------------

CORE_FIELD_DROP_ORDER: Tuple[str, ...] = (
    "appVersion",
    "userId",
    "companyId",
    "companyCode",
    "app",
    "uploadTime",
)

_STRUCTURAL_FIELDS = ("schema", "version", "truncated")


def _compact_json_data(metadata: Any) -> Optional[bytes]:
    if not isinstance(metadata, dict):
        return None
    try:
        text = json.dumps(metadata, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)
    except (TypeError, ValueError):
        return None
    return text.encode("utf-8")


def compact_json_data_fitting_capacity(metadata: Dict[str, Any], drop_order: Sequence[str],
                                       capacity_bytes: int) -> Optional[Tuple[bytes, bool]]:
    if not isinstance(metadata, dict) or len(metadata) == 0:
        return None
    payload = _compact_json_data(metadata)
    if payload is None:
        return None
    if len(payload) <= capacity_bytes:
        return payload, False
    working = dict(metadata)
    for raw_key in drop_order:
        if not isinstance(raw_key, str) or not raw_key:
            continue
        if raw_key in ("schema", "version", "truncated"):
            continue
        if raw_key not in working:
            continue
        working.pop(raw_key, None)
        working["truncated"] = True
        payload = _compact_json_data(working)
        if payload is None:
            return None
        if len(payload) <= capacity_bytes:
            return payload, True
    return None


def _has_business_field(metadata: Dict[str, Any]) -> bool:
    return any(key not in _STRUCTURAL_FIELDS for key in metadata)


def compact_payload_data_fitting_capacity(metadata: Dict[str, Any],
                                          capacity_bytes: int) -> Optional[Tuple[bytes, bool]]:
    if not isinstance(metadata, dict) or len(metadata) == 0 or capacity_bytes == 0:
        return None
    full = _compact_json_data(metadata)
    if full is None:
        return None
    if len(full) <= capacity_bytes:
        return full, False
    # 始终输出合法 JSON：先丢弃次要字段，再按核心字段次要程度继续裁剪，traceId 保留到最后。
    json_drop_order = tuple(DEFAULT_FIELD_DROP_ORDER) + CORE_FIELD_DROP_ORDER
    fitted = compact_json_data_fitting_capacity(metadata, json_drop_order, capacity_bytes)
    if fitted is not None:
        return fitted
    # 仅剩 traceId 与结构字段时仍超限：依次移除 schema、version、truncated，
    # 生成最小合法 JSON（如 {"traceId":"..."}），不再回退 v1| 紧凑串。
    working = dict(metadata)
    for key in json_drop_order:
        working.pop(key, None)
    if not _has_business_field(working):
        return None
    working["truncated"] = True
    for key in _STRUCTURAL_FIELDS:
        if key not in working:
            continue
        working.pop(key, None)
        candidate = _compact_json_data(working)
        if candidate is not None and len(candidate) <= capacity_bytes:
            return candidate, True
    return None


# ---------------------------------------------------------------------------
# 标准 8×8 DCT 嵌入与提取
# ---------------------------------------------------------------------------

def _dct_adaptive_scales(blocks: np.ndarray, strength: float) -> np.ndarray:
    """P5 标准 DCT 自适应强度缩放（blocks: (N,8,8) float64 亮度）。

    纹理度量与盲水印 _adaptive_strength_scale 同公式，但归约顺序严格复刻 iOS
    QCWatermarkDCTAdaptiveScale 的 br/bc 行优先逐项链加，保证开启时双端逐字节一致。
    """
    a = blocks[:, 0::2, 0::2]
    b = blocks[:, 0::2, 1::2]
    c = blocks[:, 1::2, 0::2]
    d = blocks[:, 1::2, 1::2]
    terms = (np.abs(a - b) + np.abs(c - d) + np.abs(a - c) + np.abs(b - d)) * 0.25
    flat = terms.reshape(blocks.shape[0], 16)
    detail_sum = np.zeros(blocks.shape[0], dtype=np.float64)
    for k in range(16):
        detail_sum += flat[:, k]
    metric = detail_sum / 16.0
    t = np.clip((metric - 2.0) / 22.0, 0.0, 1.0)
    base = float(strength)
    high = 34.0 if base < 34.0 else base * (34.0 / 28.0)
    target = base + (high - base) * t
    return np.clip(target / base, 1.0, 1.5)


def _embed_dct(rgba: np.ndarray, frame: bytes, frame_bits: int, strength: float,
               adaptive_strength: bool = False,
               cancel: Optional[CancelCheck] = None) -> np.ndarray:
    _check_cancel(cancel)
    height, width = rgba.shape[:2]
    _validate_size(width, height, frame_bits)
    cols = width // BLOCK_SIZE
    rows = height // BLOCK_SIZE
    total = cols * rows
    frame_arr = np.unpackbits(np.frombuffer(frame, dtype=np.uint8))[:frame_bits]
    bits = frame_arr[np.arange(total) % frame_bits]

    rgb = rgba[:, :, :3].astype(np.float64)
    lum = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    crop = lum[:rows * 8, :cols * 8]
    blocks = crop.reshape(rows, 8, cols, 8).transpose(0, 2, 1, 3).reshape(total, 8, 8)
    coef = dct8_forward(blocks)
    a = coef[:, 2, 3]
    b = coef[:, 3, 2]
    diff = a - b
    if adaptive_strength:
        # 仅提升幅度不改符号，提取端符号判决不受影响。
        strength_arr = float(strength) * _dct_adaptive_scales(blocks, strength)
    else:
        strength_arr = np.full(total, float(strength), dtype=np.float64)
    target = np.where(bits.astype(bool), strength_arr, -strength_arr)
    need_change = np.where(bits.astype(bool), diff < strength_arr, diff > -strength_arr)
    new_a = (a + b + target) * 0.5
    new_b = (a + b - target) * 0.5
    delta_coef = np.zeros_like(coef)
    delta_coef[:, 2, 3] = np.where(need_change, new_a - a, 0.0)
    delta_coef[:, 3, 2] = np.where(need_change, new_b - b, 0.0)
    residual = dct8_inverse(delta_coef).reshape(rows, cols, 8, 8).transpose(0, 2, 1, 3).reshape(rows * 8, cols * 8)
    out = rgba.copy()
    region = out[:rows * 8, :cols * 8, :3].astype(np.float64)
    delta = residual[:, :, None]
    _check_cancel(cancel)
    out[:rows * 8, :cols * 8, :3] = np.clip(clamp_pixel_lrint(region + delta), 0, 255).astype(np.uint8)
    out[:, :, 3] = 255
    _check_cancel(cancel)
    return out


def _decode_votes(votes_one: np.ndarray, votes_total: np.ndarray, frame_bits: int
                  ) -> Tuple[Optional[str], float]:
    raw_bits = np.where((votes_total > 0) & (votes_one * 2 > votes_total), 1, 0).astype(np.uint8)
    counted = int(np.sum(votes_total > 0))
    if counted > 0:
        majority = np.where(votes_one * 2 > votes_total, votes_one, votes_total - votes_one)
        confidence = float(np.sum(majority[votes_total > 0] / votes_total[votes_total > 0]) / counted)
    else:
        confidence = 0.0
    frame_bytes = frame_bits // 8
    for invert in (0, 1):
        bits = raw_bits ^ invert
        frame = np.packbits(bits).tobytes()[:frame_bytes]
        text = _parse_frame(frame, frame_bytes)
        if text:
            return text, confidence
    return None, confidence


def _decode_dct_pixels(rgba: np.ndarray) -> Tuple[Optional[str], float, int]:
    height, width = rgba.shape[:2]
    if width < 8 or height < 8:
        return None, 0.0, 0
    cols = width // 8
    rows = height // 8
    total = cols * rows
    if cols <= 0 or rows <= 0 or total < LEGACY_FRAME_BITS:
        return None, 0.0, total
    rgb = rgba[:, :, :3].astype(np.float64)
    lum = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
    crop = lum[:rows * 8, :cols * 8]
    blocks = crop.reshape(rows, 8, cols, 8).transpose(0, 2, 1, 3).reshape(total, 8, 8)
    coef = dct8_forward(blocks)
    diffs = coef[:, 2, 3] - coef[:, 3, 2]
    is_one = diffs > 0.0
    indices = np.arange(total, dtype=np.int64)
    legacy_one = np.bincount(indices % LEGACY_FRAME_BITS, weights=is_one.astype(np.int64),
                             minlength=LEGACY_FRAME_BITS).astype(np.int64)
    legacy_total = np.bincount(indices % LEGACY_FRAME_BITS, minlength=LEGACY_FRAME_BITS).astype(np.int64)
    full_one = full_total = None
    can_full = total >= FRAME_BITS
    if can_full:
        full_one = np.bincount(indices % FRAME_BITS, weights=is_one.astype(np.int64), minlength=FRAME_BITS).astype(np.int64)
        full_total = np.bincount(indices % FRAME_BITS, minlength=FRAME_BITS).astype(np.int64)
    text, confidence = _decode_votes(legacy_one, legacy_total, LEGACY_FRAME_BITS)
    if not text and can_full:
        text, confidence = _decode_votes(full_one, full_total, FRAME_BITS)
    if not text:
        return None, 0.0, total
    return text, confidence, total


# ---------------------------------------------------------------------------
# 扩展盲水印嵌入/提取
# ---------------------------------------------------------------------------

def _embed_extended_blind(rgba: np.ndarray, payload_data: bytes, blind_opts: BlindWatermarkOptions,
                          cancel: Optional[CancelCheck] = None) -> np.ndarray:
    _check_cancel(cancel)
    height, width = rgba.shape[:2]
    capacity_bits = _extended_capacity_bits(width, height)
    if len(payload_data) <= CORE_MAX_PAYLOAD_BYTES and capacity_bits >= CORE_MIN_BLOCKS:
        core_bits = _build_core_bits(payload_data)
        return blind._embed_raw_bits(rgba, np.frombuffer(core_bits, dtype=np.uint8),
                                     len(core_bits), blind_opts, cancel=cancel)
    bits, _ = _build_extended_bits(payload_data, capacity_bits)
    return blind._embed_raw_bits(rgba, bits, int(len(bits)), blind_opts, cancel=cancel)


def _create_extended_carrier(payload_data: bytes, width: int, height: int,
                             blind_opts: BlindWatermarkOptions,
                             cancel: Optional[CancelCheck] = None) -> Image.Image:
    resolved_width = DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = DEFAULT_CARRIER_SIZE if height == 0 else height
    if (resolved_width <= 0 or resolved_height <= 0
            or not _blind_image_size_supported(resolved_width, resolved_height)):
        raise _error(ERR_INVALID_ARGUMENT, "水印生成失败：尺寸需在 1..16384 且总像素不超过 200,000,000。")
    max_payload = extended_max_payload_bytes(resolved_width, resolved_height)
    if len(payload_data) == 0 or len(payload_data) > max_payload:
        raise _error(ERR_INVALID_PAYLOAD,
                     f"水印生成失败：当前文本 UTF-8 长度为 {len(payload_data)} 字节，超过 {resolved_width}×{resolved_height} 载体扩展模式上限 {max_payload} 字节，请缩短文本或增大载体尺寸。")
    capacity_bits = _extended_capacity_bits(resolved_width, resolved_height)
    if len(payload_data) <= CORE_MAX_PAYLOAD_BYTES and capacity_bits >= CORE_MIN_BLOCKS:
        core_bits = _build_core_bits(payload_data)
        bits = np.frombuffer(core_bits, dtype=np.uint8)
    else:
        bits, _required = _build_extended_bits(payload_data, capacity_bits)
    _check_cancel(cancel)
    carrier_img = blind.create_carrier_pixels(resolved_width, resolved_height, neutral=True)
    _check_cancel(cancel)
    carrier = np.asarray(carrier_img, dtype=np.uint8)
    out = blind._embed_raw_bits(carrier, bits, int(len(bits)), blind_opts, cancel=cancel)
    _check_cancel(cancel)
    return create_image(out)


def _extract_extended(rgba: np.ndarray) -> Optional[WatermarkResult]:
    height, width = rgba.shape[:2]
    if not _blind_image_size_supported(width, height):
        return None
    pixels = float(width) * float(height)
    large_image = pixels > 4200000.0
    capacity_bits = _extended_capacity_bits(width, height)
    if capacity_bits < EXTENDED_HEADER_BYTES * 8 + 8:
        return None
    small_image = pixels < 2000000.0
    if small_image:
        _report_progress("扩展帧核心", 0.72)
        if _is_cancelled():
            return None
        core = _extract_core_robust(rgba)
        if core is not None:
            return core
    strong = _make_extended_blind_options(EXTENDED_BLIND_STRENGTH)
    legacy_strong = _make_extended_blind_options(EXTENDED_LEGACY_BLIND_STRENGTH)
    legacy = blind.default_options()
    attempts = [strong] if large_image else [strong, legacy_strong, legacy]
    attempt_total = 4 * len(attempts)
    attempt_index = 0
    for turns in range(4):
        candidate = rotate_quarter_rgba(rgba, turns) if turns else rgba
        for attempt in attempts:
            attempt_index += 1
            _report_progress(f"扩展帧 旋转 {turns * 90}° 档 {attempt_index}/{attempt_total}",
                             0.74 + 0.25 * attempt_index / attempt_total)
            if _is_cancelled():
                return None
            try:
                raw = blind._extract_raw_result(candidate, capacity_bits, attempt)
            except QCWatermarkError:
                continue
            parsed = _parse_extended_candidates(raw, capacity_bits)
            if parsed is not None:
                text, required_bits = parsed
                return WatermarkResult(text=text, confidence=raw.confidence, block_count=raw.block_count,
                                       algorithm=ALGO_BLIND, frame_bits=required_bits, extended=True)
    return None if small_image else _extract_core_robust(rgba)


def _blind_result_to_watermark(result: blind.BlindWatermarkResult) -> WatermarkResult:
    return WatermarkResult(text=result.text or "", confidence=result.confidence,
                           block_count=result.block_count, algorithm=ALGO_BLIND,
                           frame_bits=result.frame_bits, extended=False)


def _extract_fixed_blind(rgba: np.ndarray, try_gains: bool = False,
                         channel_adaptive: bool = False) -> Optional[blind.BlindWatermarkResult]:
    # 单次扫描同时得到全通道与仅亮度两套投票，替代原先的两次全图扫描。
    legacy_opts = blind.default_options()
    try:
        result = blind._decode_pixel_frame(rgba, legacy_opts, also_luma=True, try_gains=try_gains,
                                           channel_adaptive=channel_adaptive)
    except QCWatermarkError:
        return None
    return result if result is not None and result.valid else None


# 盲水印固定帧缩放恢复候选：常见整体缩放攻击（0.5/0.75/0.9/1.25/1.5）的逆比例。
# 仅在固定帧+旋转+扩展帧全部失败后尝试（提取端附加回退，不改嵌入位流）。
# 与 iOS 端 QCBlindScaleRecoveryFactorsInternal 逐项对齐。
BLIND_SCALE_RECOVERY_FACTORS = (2.0, 4.0 / 3.0, 10.0 / 9.0, 0.8, 2.0 / 3.0, 0.5)
# 下采样（0.5 / 0.75）反向上采样时，双线性插值会额外平滑掉调制深度；
# 对这两个逆比例在双线性失败后追加双三次/Lanczos 重采样候选（仅提取端增强，不改嵌入位流）。
BLIND_SCALE_ALT_FILTER_FACTORS = (2.0, 4.0 / 3.0, 0.5)


def _resize_rgba_with_filter(rgba: np.ndarray, width: int, height: int, resample) -> np.ndarray:
    image = Image.fromarray(np.ascontiguousarray(rgba))
    resized = image.resize((int(width), int(height)), resample)
    return np.asarray(resized.convert("RGBA"), dtype=np.uint8).copy()


def _extract_blind_scale_search(rgba: np.ndarray, channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    """整体缩放攻击恢复：按候选逆比例重采样回近似原尺寸后走固定帧提取。"""
    height, width = rgba.shape[:2]
    resampling = getattr(Image, "Resampling", Image)
    for i, factor in enumerate(BLIND_SCALE_RECOVERY_FACTORS):
        if _is_cancelled():
            return None
        _report_progress("盲水印缩放恢复", 0.92 + 0.01 * i)
        nw = max(8, int(round(width * factor)))
        nh = max(8, int(round(height * factor)))
        if nw == width and nh == height:
            continue
        if nw * nh > 64000000 or nw > 16384 or nh > 16384:
            continue
        scaled = resize_rgba_bilinear(rgba, nw, nh)
        blind_result = _extract_fixed_blind(scaled, try_gains=True, channel_adaptive=channel_adaptive)
        if blind_result is not None:
            return _blind_result_to_watermark(blind_result)
        if factor in BLIND_SCALE_ALT_FILTER_FACTORS:
            for resample in (resampling.BICUBIC, resampling.LANCZOS):
                if _is_cancelled():
                    return None
                alt = _resize_rgba_with_filter(rgba, nw, nh, resample)
                blind_result = _extract_fixed_blind(alt, try_gains=True,
                                                    channel_adaptive=channel_adaptive)
                if blind_result is not None:
                    return _blind_result_to_watermark(blind_result)
    return None


def _extract_blind_fallback(rgba: np.ndarray, channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    height, width = rgba.shape[:2]
    pixel_count = float(width) * float(height)
    small = pixel_count <= 4200000.0
    # 各阶段进度区间：DCT 已占 0..0.2，盲水印 0.2..0.7，扩展帧 0.7..1.0。
    _report_progress("盲水印固定帧", 0.20)
    if _is_cancelled():
        return None
    blind_result = _extract_fixed_blind(rgba, try_gains=True, channel_adaptive=channel_adaptive)
    if blind_result is not None:
        return _blind_result_to_watermark(blind_result)
    if small:
        for turns in range(1, 4):
            _report_progress(f"盲水印固定帧 旋转 {turns * 90}°", 0.20 + 0.1 * turns)
            if _is_cancelled():
                return None
            rotated = rotate_quarter_rgba(rgba, turns)
            blind_result = _extract_fixed_blind(rotated, try_gains=True,
                                                channel_adaptive=channel_adaptive)
            if blind_result is not None:
                return _blind_result_to_watermark(blind_result)
        _report_progress("扩展帧", 0.70)
        if _is_cancelled():
            return None
        extended_result = _extract_extended(rgba)
        if extended_result is not None:
            return extended_result
        return _extract_blind_scale_search(rgba, channel_adaptive=channel_adaptive)
    _report_progress("扩展帧", 0.70)
    if _is_cancelled():
        return None
    extended_result = _extract_extended(rgba)
    if extended_result is not None:
        return extended_result
    if pixel_count <= 64000000.0:
        for turns in range(1, 4):
            _report_progress(f"盲水印固定帧 旋转 {turns * 90}°", 0.70 + 0.1 * turns)
            if _is_cancelled():
                return None
            rotated = rotate_quarter_rgba(rgba, turns)
            blind_result = _extract_fixed_blind(rotated, try_gains=True,
                                                channel_adaptive=channel_adaptive)
            if blind_result is not None:
                return _blind_result_to_watermark(blind_result)
    return _extract_blind_scale_search(rgba, channel_adaptive=channel_adaptive)




# ---------------------------------------------------------------------------
# 多水印叠加（标准 DCT 层 + 抗攻击盲水印层共存于同一张图片）
# ---------------------------------------------------------------------------

def embed_layers(image, layers: Sequence["WatermarkLayer"],
                 cancel: Optional[CancelCheck] = None) -> Image.Image:
    """在同图叠加多层水印。

    标准 DCT 层（8×8 DCT 中频差分）与抗攻击盲水印层（Haar+DCT4+SVD）作用于不同频域，
    可同时存在于同一张图而互不覆盖；同一算法叠加两层会互相覆盖，因此直接报错。
    每层固定使用默认强度 24，便于用 ``extract_layers`` 一次性取回全部层。
    """
    if image is None:
        raise _error(ERR_NIL_IMAGE, "水印生成失败：输入图像为空。")
    if not layers:
        raise _error(ERR_INVALID_ARGUMENT, "水印生成失败：至少需要指定一层水印。")
    seen: set[int] = set()
    for layer in layers:
        if layer.algorithm not in (ALGO_DCT, ALGO_BLIND):
            raise _error(ERR_INVALID_ARGUMENT, f"水印生成失败：不支持的水印层算法 {layer.algorithm}。")
        if layer.algorithm in seen:
            raise _error(ERR_INVALID_ARGUMENT, "水印生成失败：同一算法叠加多层会互相覆盖，仅支持 DCT 层与盲水印层各一层。")
        seen.add(layer.algorithm)
    current = image
    for layer in layers:
        _check_cancel(cancel)
        current = embed_image(current, layer.payload,
                              WatermarkOptions(algorithm=layer.algorithm, strength=24.0),
                              cancel=cancel)
    return current


def extract_layers(image) -> list[WatermarkResult]:
    """分别提取同图中的标准 DCT 层与抗攻击盲水印层，返回命中的层结果列表（DCT 在前）。"""
    if image is None:
        raise _error(ERR_NIL_IMAGE, "水印提取失败：输入图像为空。")
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    _validate_size(width, height, LEGACY_FRAME_BITS)
    results: list[WatermarkResult] = []
    dct_text, dct_conf, dct_blocks = _decode_dct_pixels(rgba)
    if not dct_text:
        for turns in range(1, 4):
            rotated = rotate_quarter_rgba(rgba, turns)
            dct_text, dct_conf, dct_blocks = _decode_dct_pixels(rotated)
            if dct_text:
                break
    if dct_text:
        payload_bytes = len(dct_text.encode("utf-8"))
        frame_bits = LEGACY_FRAME_BITS if payload_bytes <= LEGACY_PAYLOAD_BYTES else FRAME_BITS
        results.append(WatermarkResult(text=dct_text, confidence=dct_conf, block_count=dct_blocks,
                                       algorithm=ALGO_DCT, frame_bits=frame_bits, extended=False))
    blind_result = _extract_fixed_blind(rgba, try_gains=True)
    if blind_result is not None:
        results.append(_blind_result_to_watermark(blind_result))
    return results


# ---------------------------------------------------------------------------
# 标准 DCT 载体绘制（与 iOS QCCarrierRender.h 逐字节一致的确定性渲染）
# ---------------------------------------------------------------------------

def _create_dct_carrier_pixels(width: int, height: int) -> Image.Image:
    """生成标准 DCT 水印载体图像，像素与 iOS `QCCarrierKindDCT` 输出一致。"""
    rgba = _carrier.render_carrier_pixels(width, height, 2)
    return Image.fromarray(rgba, mode="RGBA")


# ---------------------------------------------------------------------------
# 公开 API（对应 QCWatermark.h）
# ---------------------------------------------------------------------------

def embed_image(image, payload: str, opts: Optional[WatermarkOptions] = None,
                cancel: Optional[CancelCheck] = None) -> Image.Image:
    _check_cancel(cancel)
    if image is None:
        raise _error(ERR_NIL_IMAGE, "水印生成失败：输入图像为空。")
    if not isinstance(payload, str) or not payload:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 不能为空。")
    payload_data = payload.encode("utf-8")
    if not payload_data:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 无法按 UTF-8 编码。")
    rgba = load_image(image)
    _check_cancel(cancel)
    height, width = rgba.shape[:2]

    if len(payload_data) > PAYLOAD_BYTES:
        strength, algorithm, _luma = _resolve_options(opts)
        if algorithm != ALGO_BLIND:
            raise _error(ERR_INVALID_PAYLOAD,
                         f"水印生成失败：当前文本 UTF-8 长度为 {len(payload_data)} 字节：标准 DCT 最多 58 字节（27..58 字节使用 512-bit 帧），请缩短文本或切换抗攻击盲水印（600×600 扩展模式最多 {extended_max_payload_bytes(0, 0)} 字节）。")
        blind_opts = _make_extended_blind_options(EXTENDED_BLIND_STRENGTH)
        out = _embed_extended_blind(rgba, payload_data, blind_opts, cancel=cancel)
        _check_cancel(cancel)
        return create_image(out)

    frame, frame_bits = _build_frame(payload)
    strength, algorithm, luma_only = _resolve_options(opts)
    resolved = opts if opts is not None else WatermarkOptions()
    if algorithm == ALGO_BLIND:
        blind_opts = _make_blind_options(strength)
        blind_opts.luma_only = luma_only
        blind_opts.adaptive_strength = bool(resolved.adaptive_strength)
        blind_opts.texture_visibility = bool(resolved.texture_visibility)
        blind_opts.frame_ecc = bool(resolved.frame_ecc)
        blind_opts.saturation_headroom = bool(resolved.saturation_headroom)
        blind_opts.highlight_headroom = bool(resolved.highlight_headroom)
        blind_opts.downscale_robust = bool(resolved.downscale_robust)
        out = blind.embed_image(image, payload, blind_opts, cancel=cancel)
        _check_cancel(cancel)
        return out
    out = _embed_dct(rgba, frame, frame_bits, strength, bool(resolved.adaptive_strength),
                     cancel=cancel)
    _check_cancel(cancel)
    return create_image(out)


def create_carrier_image(payload: str, width: int = 0, height: int = 0,
                         opts: Optional[WatermarkOptions] = None,
                         cancel: Optional[CancelCheck] = None) -> Image.Image:
    _check_cancel(cancel)
    if not isinstance(payload, str) or not payload:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 不能为空。")
    payload_data = payload.encode("utf-8")
    if not payload_data:
        raise _error(ERR_INVALID_PAYLOAD, "水印生成失败：payload 无法按 UTF-8 编码。")
    if len(payload_data) > PAYLOAD_BYTES:
        _strength, algorithm, _luma = _resolve_options(opts)
        if algorithm != ALGO_BLIND:
            raise _error(ERR_INVALID_PAYLOAD,
                         f"水印生成失败：当前文本 UTF-8 长度为 {len(payload_data)} 字节：标准 DCT 最多 58 字节（27..58 字节使用 512-bit 帧），请缩短文本或切换抗攻击盲水印（600×600 扩展模式最多 {extended_max_payload_bytes(0, 0)} 字节）。")
        blind_opts = _make_extended_blind_options(EXTENDED_BLIND_STRENGTH)
        out = _create_extended_carrier(payload_data, width, height, blind_opts, cancel=cancel)
        _check_cancel(cancel)
        return out

    frame, frame_bits = _build_frame(payload)
    strength, algorithm, luma_only = _resolve_options(opts)
    resolved = opts if opts is not None else WatermarkOptions()
    if algorithm == ALGO_BLIND:
        blind_opts = _make_blind_options(strength)
        blind_opts.luma_only = luma_only
        blind_opts.adaptive_strength = bool(resolved.adaptive_strength)
        blind_opts.texture_visibility = bool(resolved.texture_visibility)
        blind_opts.frame_ecc = bool(resolved.frame_ecc)
        blind_opts.saturation_headroom = bool(resolved.saturation_headroom)
        blind_opts.highlight_headroom = bool(resolved.highlight_headroom)
        blind_opts.downscale_robust = bool(resolved.downscale_robust)
        out = blind.create_carrier_image(payload, width, height, blind_opts, cancel=cancel)
        _check_cancel(cancel)
        return out
    resolved_width = DEFAULT_CARRIER_SIZE if width == 0 else width
    resolved_height = DEFAULT_CARRIER_SIZE if height == 0 else height
    if resolved_width <= 0 or resolved_height <= 0 or resolved_width > 4096 or resolved_height > 4096:
        raise _error(ERR_INVALID_ARGUMENT, "水印载体生成失败：尺寸需在 1..4096。")
    _validate_size(resolved_width, resolved_height, frame_bits)
    _check_cancel(cancel)
    carrier = _create_dct_carrier_pixels(resolved_width, resolved_height)
    _check_cancel(cancel)
    rgba = _embed_dct(np.asarray(carrier, dtype=np.uint8), frame, frame_bits, strength,
                      bool(resolved.adaptive_strength), cancel=cancel)
    _check_cancel(cancel)
    return create_image(rgba)


def generate_png_data(payload: str, width: int = 0, height: int = 0,
                      opts: Optional[WatermarkOptions] = None) -> bytes:
    img = create_carrier_image(payload, width, height, opts)
    return encode_image(img, "public.png", 1.0)


def write_png_data_to_file(payload: str, file_path: str, width: int = 0, height: int = 0,
                           opts: Optional[WatermarkOptions] = None) -> None:
    if not isinstance(file_path, str) or not file_path:
        raise _error(ERR_INVALID_ARGUMENT, "水印写出失败：文件路径不能为空。")
    data = generate_png_data(payload, width, height, opts)
    try:
        with open(file_path, "wb") as f:
            f.write(data)
    except OSError as exc:
        raise _error(ERR_INVALID_ARGUMENT, f"水印写出失败：{exc}")


def extract(image, error_on_failure: bool = False,
            progress: Optional[ProgressCallback] = None,
            cancel: Optional[CancelCheck] = None,
            deadline: Optional[float] = None,
            geometry_search: bool = False,
            geometry_timeout: float = 3.0,
            use_cache: bool = True,
            channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    """从图片提取隐藏水印（标准 DCT 优先，再回退盲水印/扩展自由水印）。

    :param image: PIL Image 或 RGBA ndarray。
    :param error_on_failure: 为 True 时未检测到水印抛出异常，否则返回 None。
    :param progress: 可选回调 ``(stage, fraction)``，fraction 为 0..1；回调异常不影响提取。
    :param cancel: 可选回调，返回 True 时在下一阶段边界中止提取并返回 None。
    :param deadline: 可选时间预算，``time.monotonic()`` 绝对秒值；到达后在下一阶段边界
        中止提取并返回 None。默认 None 不限时，保持旧行为。
    :param geometry_search: 为 True 时在常规回退链失败后追加几何恢复兜底：
        小角度旋转（±0.5°..±5° 步长 0.5°）与无原图裁剪/留白/缩放自动恢复；默认关闭保持旧行为。
    :param geometry_timeout: 几何恢复阶段的时间预算（秒），<=0 表示不限时。
    :param use_cache: 为 True 且不带进度/取消/时间预算时，复用相同像素与开关的提取结果。
    :return: 返回提取结果；未检测到时按 error_on_failure 返回 None 或抛出异常。
    """
    if image is None:
        raise _error(ERR_NIL_IMAGE, "水印提取失败：输入图像为空。")
    rgba = load_image(image)
    height, width = rgba.shape[:2]
    _validate_size(width, height, LEGACY_FRAME_BITS)
    cache_key = None
    if use_cache and progress is None and cancel is None and deadline is None:
        contiguous = np.ascontiguousarray(rgba)
        digest = hashlib.sha1(memoryview(contiguous).cast("B")).digest()
        cache_key = (digest, int(height), int(width), bool(geometry_search),
                     bool(channel_adaptive))
        cached = _cache_lookup(cache_key)
        if cached is not _EXTRACT_CACHE_MISS:
            result = cached
            if result is None and error_on_failure:
                raise _error(ERR_NOT_DETECTED, "水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。")
            return result
    previous = getattr(_progress_ctx, "state", None)
    _progress_ctx.state = _ProgressState(progress, cancel, deadline)
    try:
        result = _extract_with_context(rgba, False, channel_adaptive)
        if result is None and geometry_search and not _is_cancelled():
            result = _extract_with_geometry_search(rgba, geometry_timeout, channel_adaptive)
        if result is None and error_on_failure:
            raise _error(ERR_NOT_DETECTED, "水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。")
        if cache_key is not None:
            _cache_store(cache_key, result)
        return result
    finally:
        _progress_ctx.state = previous


def _extract_quick_core(rgba: np.ndarray, channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    """几何候选图上的轻量提取：标准 DCT + 盲水印固定帧 + 扩展帧（不含旋转/缩放搜索）。"""
    text, confidence, blocks = _decode_dct_pixels(rgba)
    if text:
        payload_bytes = len(text.encode("utf-8"))
        frame_bits = LEGACY_FRAME_BITS if payload_bytes <= LEGACY_PAYLOAD_BYTES else FRAME_BITS
        return WatermarkResult(text=text, confidence=confidence, block_count=blocks,
                               algorithm=ALGO_DCT, frame_bits=frame_bits, extended=False)
    if _is_cancelled():
        return None
    fixed = _extract_fixed_blind(rgba, try_gains=True, channel_adaptive=channel_adaptive)
    if fixed is not None:
        return _blind_result_to_watermark(fixed)
    if _is_cancelled():
        return None
    return _extract_extended(rgba)


GEOMETRY_ROTATION_RANGE = 5.0
GEOMETRY_ROTATION_STEP = 0.5


def _extract_with_geometry_search(rgba: np.ndarray,
                                  timeout_seconds: Optional[float],
                                  channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    """小角度旋转 + 无原图裁剪/留白/缩放自动恢复兜底（提取端增强，不改嵌入位流）。"""
    from . import recovery  # 延迟导入，避免 watermark/recovery 循环依赖
    height, width = rgba.shape[:2]
    deadline = None
    if timeout_seconds is not None and float(timeout_seconds) > 0.0:
        deadline = time.monotonic() + float(timeout_seconds)
    base_image = create_image(rgba)
    # 1) 小角度旋转：由小到大交替尝试 ±angle，减少校正残差
    steps = int(round(GEOMETRY_ROTATION_RANGE / GEOMETRY_ROTATION_STEP))
    angles = []
    for k in range(1, steps + 1):
        angles.append(k * GEOMETRY_ROTATION_STEP)
        angles.append(-k * GEOMETRY_ROTATION_STEP)
    for angle in angles:
        if _is_cancelled():
            return None
        if deadline is not None and time.monotonic() >= deadline:
            return None
        _report_progress(f"几何恢复 旋转 {angle:+.1f}°", 0.95)
        rotated = recovery.recover_rotation(base_image, angle, (width, height))
        candidate = load_image(rotated)
        result = _extract_quick_core(candidate, channel_adaptive=channel_adaptive)
        if result is not None:
            return result
    # 2) 无原图裁剪/留白/旋转感知自动恢复
    if _is_cancelled():
        return None
    if deadline is not None:
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            return None
    else:
        remaining = 3.0
    _report_progress("几何恢复 自动裁剪/留白", 0.98)
    try:
        return recovery.extract_crop_auto_rotation_aware_with_timeout(base_image, remaining)
    except QCWatermarkError:
        return None


def _extract_with_context(rgba: np.ndarray, error_on_failure: bool,
                          channel_adaptive: bool = False) -> Optional[WatermarkResult]:
    height, width = rgba.shape[:2]
    pixel_count = float(width) * float(height)
    _report_progress("标准 DCT", 0.02)
    if pixel_count > 16000000.0:
        # 大图直接按条带逻辑等价地使用同一像素解码（Python 版已用批量 DCT）
        text, confidence, blocks = _decode_dct_pixels(rgba)
        if text:
            payload_bytes = len(text.encode("utf-8"))
            frame_bits = LEGACY_FRAME_BITS if payload_bytes <= LEGACY_PAYLOAD_BYTES else FRAME_BITS
            return WatermarkResult(text=text, confidence=confidence, block_count=blocks,
                                   algorithm=ALGO_DCT, frame_bits=frame_bits, extended=False)
        if _is_cancelled():
            return None
        result = _extract_blind_fallback(rgba, channel_adaptive=channel_adaptive)
        if result is not None:
            return result
        if error_on_failure:
            raise _error(ERR_NOT_DETECTED, "水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。")
        return None

    # 1) 原尺寸对齐提取
    found_text, confidence, total_blocks = _decode_dct_pixels(rgba)
    processed_blocks = (width // 8) * (height // 8)
    block_budget = DCT_BLOCK_BUDGET
    # 2) 四方向旋转回退
    if not found_text:
        for turns in range(1, 4):
            candidate_blocks = (width // 8) * (height // 8)
            if processed_blocks + candidate_blocks > block_budget:
                break
            _report_progress(f"标准 DCT 旋转 {turns * 90}°", 0.02 + 0.05 * turns)
            if _is_cancelled():
                return None
            rotated = rotate_quarter_rgba(rgba, turns)
            processed_blocks += candidate_blocks
            found_text, confidence, total_blocks = _decode_dct_pixels(rotated)
            if found_text:
                break
    # 3) 等比缩放 × 四方向回退
    if not found_text:
        for scale in DCT_FALLBACK_SCALES:
            if found_text:
                break
            target_w = int(round(width * scale))
            target_h = int(round(height * scale))
            if (target_w < 8 * 16 or target_h < 8 * 16 or target_w > 8192 or target_h > 8192):
                continue
            candidate_blocks = (target_w // 8) * (target_h // 8)
            if processed_blocks + candidate_blocks > block_budget:
                break
            scaled = resize_rgba_bilinear(rgba, target_w, target_h)
            for turns in range(4):
                if processed_blocks + candidate_blocks > block_budget:
                    break
                if _is_cancelled():
                    return None
                rotated = rotate_quarter_rgba(scaled, turns) if turns else scaled
                processed_blocks += candidate_blocks
                found_text, confidence, total_blocks = _decode_dct_pixels(rotated)
                if found_text:
                    break
    # 4) 盲水印/扩展回退
    if not found_text:
        if _is_cancelled():
            return None
        result = _extract_blind_fallback(rgba, channel_adaptive=channel_adaptive)
        if result is not None:
            return result
        if error_on_failure:
            raise _error(ERR_NOT_DETECTED, "水印提取失败：未检测到有效水印，或图片已被大幅裁剪、透视变形。")
        return None
    payload_bytes = len(found_text.encode("utf-8"))
    frame_bits = LEGACY_FRAME_BITS if payload_bytes <= LEGACY_PAYLOAD_BYTES else FRAME_BITS
    return WatermarkResult(text=found_text, confidence=confidence, block_count=total_blocks,
                           algorithm=ALGO_DCT, frame_bits=frame_bits, extended=False)