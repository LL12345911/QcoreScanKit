"""纯文本盲水印（零宽字符载体）P1/P2。

P1 核心：
- 把带版本/长度/CRC32/HMAC 的载荷帧做密码派生密钥流白化后，使用不可见零宽字符
  （U+2060 / U+FEFF）写入纯文本；
- 提取时扫描所有候选标记段，逐段校验帧头、CRC32 与 HMAC，命中才返回载荷。

P2 冗余：
- ``repeat > 1`` 时把同一编码帧分散写入文本多个位置，提取端逐段校验，
  任一完整副本通过校验即恢复，可容忍局部编辑破坏其中一部分副本。

本模块为独立新增能力，不改变现有图像/视频水印与位流格式，也不接入默认流程。
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
import struct
import zlib
from dataclasses import dataclass
from typing import Protocol, runtime_checkable

MAGIC = b"QCWT"
FRAME_VERSION = 1
_HEADER = struct.Struct(">4sBBI")
_CRC_BYTES = 4
_TAG_BYTES = 16
_MIN_FRAME_BYTES = _HEADER.size + _CRC_BYTES + _TAG_BYTES
_MAX_PAYLOAD_BYTES = 0xFFFFFFFF
_KEY_SALT = b"qcore-text-watermark-v1"
_KEY_ITERATIONS = 1000

DEFAULT_MARKER_ZERO = "\u2060"
DEFAULT_MARKER_ONE = "\ufeff"


@dataclass(frozen=True)
class TextWatermarkOptions:
    """文本盲水印选项；所有新增行为均为显式调用，默认不影响既有链路。"""

    password: bytes | str = b""
    marker_zero: str = DEFAULT_MARKER_ZERO
    marker_one: str = DEFAULT_MARKER_ONE
    position: int | str | None = None
    repeat: int = 1
    strip_existing: bool = True


@dataclass(frozen=True)
class TextWatermarkResult:
    payload: bytes
    frame_version: int = FRAME_VERSION
    confidence: float = 1.0


@runtime_checkable
class TextInsertStrategy(Protocol):
    name: str

    def insert(self, text: str, encoded_bits: str, options: TextWatermarkOptions) -> str:
        ...

    def candidates(self, text: str, options: TextWatermarkOptions) -> list[str]:
        ...


def _validate_options(options: TextWatermarkOptions) -> None:
    if not isinstance(options.marker_zero, str) or len(options.marker_zero) != 1:
        raise ValueError("marker_zero 必须是单个字符")
    if not isinstance(options.marker_one, str) or len(options.marker_one) != 1:
        raise ValueError("marker_one 必须是单个字符")
    if options.marker_zero == options.marker_one:
        raise ValueError("marker_zero 与 marker_one 不能相同")
    if not isinstance(options.repeat, int) or isinstance(options.repeat, bool) or options.repeat < 1:
        raise ValueError("repeat 必须是 >= 1 的整数")


def _normalize_password(password: bytes | str) -> bytes:
    if isinstance(password, str):
        return password.encode("utf-8")
    if isinstance(password, (bytes, bytearray, memoryview)):
        return bytes(password)
    raise TypeError("password 必须是 bytes 或 str")


def _derive_key(password: bytes | str) -> bytes:
    return hashlib.pbkdf2_hmac(
        "sha256", _normalize_password(password), _KEY_SALT, _KEY_ITERATIONS, dklen=32
    )


def _keystream_xor(data: bytes, key: bytes) -> bytes:
    if not data:
        return b""
    blocks = (len(data) + 31) // 32
    stream = bytearray()
    for index in range(blocks):
        stream.extend(
            hmac.new(key, b"QCWT-STREAM" + index.to_bytes(4, "big"), hashlib.sha256).digest()
        )
    return bytes(a ^ b for a, b in zip(data, stream))


def _encode_frame(payload: bytes, password: bytes | str) -> bytes:
    if len(payload) > _MAX_PAYLOAD_BYTES:
        raise ValueError("载荷过长")
    key = _derive_key(password)
    core = _HEADER.pack(MAGIC, FRAME_VERSION, 0, len(payload)) + payload
    crc = zlib.crc32(core) & 0xFFFFFFFF
    with_crc = core + struct.pack(">I", crc)
    tag = hmac.new(key, b"QCWT-AUTH" + with_crc, hashlib.sha256).digest()[:_TAG_BYTES]
    return _keystream_xor(with_crc + tag, key)


def _bits_to_bytes(bits: str) -> bytes | None:
    if not bits or len(bits) % 8 != 0:
        return None
    if any(ch not in "01" for ch in bits):
        return None
    out = bytearray(len(bits) // 8)
    for i in range(len(out)):
        out[i] = int(bits[i * 8:(i + 1) * 8], 2)
    return bytes(out)


def _decode_candidate(bits: str, password: bytes | str) -> TextWatermarkResult | None:
    if len(bits) < _MIN_FRAME_BYTES * 8:
        return None
    encrypted = _bits_to_bytes(bits)
    if encrypted is None or len(encrypted) < _MIN_FRAME_BYTES:
        return None
    key = _derive_key(password)
    frame_all = _keystream_xor(encrypted, key)
    magic, version, _flags, payload_len = _HEADER.unpack_from(frame_all, 0)
    if magic != MAGIC or version != FRAME_VERSION:
        return None
    if payload_len > _MAX_PAYLOAD_BYTES:
        return None
    frame_len = _HEADER.size + payload_len + _CRC_BYTES + _TAG_BYTES
    if frame_len > len(frame_all):
        return None
    frame = frame_all[:frame_len]
    core_end = _HEADER.size + payload_len
    expected_crc = struct.unpack_from(">I", frame, core_end)[0]
    if zlib.crc32(frame[:core_end]) & 0xFFFFFFFF != expected_crc:
        return None
    expected_tag = hmac.new(key, b"QCWT-AUTH" + frame[:core_end + _CRC_BYTES],
                            hashlib.sha256).digest()[:_TAG_BYTES]
    if not hmac.compare_digest(frame[core_end + _CRC_BYTES:], expected_tag):
        return None
    payload = frame[_HEADER.size:core_end]
    return TextWatermarkResult(payload=payload, frame_version=FRAME_VERSION, confidence=1.0)


def _resolve_position(length: int, position: int | str | None) -> int:
    if position is None or position == "end":
        return length
    if position == "start":
        return 0
    if position == "auto":
        return 0 if length == 0 else secrets.randbelow(length + 1)
    if isinstance(position, int) and not isinstance(position, bool):
        return max(0, min(length, position))
    raise ValueError("position 必须是 None/'end'/'start'/'auto' 或整数")


def _repeat_positions(length: int, repeat: int) -> list[int]:
    if repeat > 1 and length < repeat - 1:
        raise ValueError("文本过短，无法放置指定数量的独立副本")
    if repeat == 1:
        return [length]
    positions = [int(round(i * length / (repeat - 1))) for i in range(repeat)]
    if len(set(positions)) != repeat:
        raise ValueError("文本过短，无法放置指定数量的独立副本")
    return positions


class ZeroWidthInsertStrategy:
    """零宽字符插入策略：每个比特映射为一个不可见字符，支持单副本与多副本分散嵌入。"""

    name = "zero_width"

    def insert(self, text: str, encoded_bits: str, options: TextWatermarkOptions) -> str:
        if not encoded_bits or any(ch not in "01" for ch in encoded_bits):
            raise ValueError("encoded_bits 只能包含 0/1")
        marker_zero = options.marker_zero
        marker_one = options.marker_one
        markers = "".join(marker_zero if bit == "0" else marker_one for bit in encoded_bits)
        if options.repeat == 1:
            position = _resolve_position(len(text), options.position)
            return text[:position] + markers + text[position:]
        positions = _repeat_positions(len(text), options.repeat)
        result = text
        # 从后往前插入，保证前面的位置索引仍然有效。
        for position in sorted(positions, reverse=True):
            result = result[:position] + markers + result[position:]
        return result

    def candidates(self, text: str, options: TextWatermarkOptions) -> list[str]:
        marker_zero = options.marker_zero
        marker_one = options.marker_one
        candidates: list[str] = []
        current: list[str] = []
        for char in text:
            if char == marker_zero:
                current.append("0")
            elif char == marker_one:
                current.append("1")
            elif current:
                candidates.append("".join(current))
                current.clear()
        if current:
            candidates.append("".join(current))
        return candidates


_STRATEGY = ZeroWidthInsertStrategy()


def remove_text_watermark(text: str, options: TextWatermarkOptions | None = None) -> str:
    """移除文本中所有配置的零宽标记字符。"""
    opts = options or TextWatermarkOptions()
    _validate_options(opts)
    markers = {opts.marker_zero, opts.marker_one}
    return "".join(ch for ch in text if ch not in markers)


def embed_text(text: str, payload: bytes | str,
               options: TextWatermarkOptions | None = None) -> str:
    """把载荷以不可见零宽字符嵌入纯文本。"""
    if not isinstance(text, str):
        raise TypeError("text 必须是 str")
    if isinstance(payload, str):
        payload_bytes = payload.encode("utf-8")
    elif isinstance(payload, (bytes, bytearray, memoryview)):
        payload_bytes = bytes(payload)
    else:
        raise TypeError("payload 必须是 bytes 或 str")
    opts = options or TextWatermarkOptions()
    _validate_options(opts)
    if opts.strip_existing:
        text = remove_text_watermark(text, opts)
    frame = _encode_frame(payload_bytes, opts.password)
    bits = "".join(f"{byte:08b}" for byte in frame)
    return _STRATEGY.insert(text, bits, opts)


def extract_text(text: str,
                 options: TextWatermarkOptions | None = None) -> TextWatermarkResult | None:
    """扫描并校验文本中的零宽水印帧；无有效水印返回 None。"""
    if not isinstance(text, str):
        raise TypeError("text 必须是 str")
    opts = options or TextWatermarkOptions()
    _validate_options(opts)
    for bits in _STRATEGY.candidates(text, opts):
        result = _decode_candidate(bits, opts.password)
        if result is not None:
            return result
    return None
