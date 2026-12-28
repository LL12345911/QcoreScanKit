"""QR Code(Model 2) 编码与可配置花式样式渲染（Python 移植版）。

编码部分对齐 iOS `QCQREncode.h`：Numeric / Alphanumeric / Byte 混合分段、ECI 26、
Reed-Solomon 分块交织、8 种掩码罚分自动选择、版本与纠错自动提升。
渲染部分提供草料式可配置样式：码点形状、码眼外框/内点形状、纯色/线性渐变、
码背景、码边距、Logo 形状/大小/底色与阴影留白，以及 8 套内置风格预设。
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple, Union

import numpy as np
from PIL import Image, ImageDraw

from .qr_tables import QR_ALIGNMENT_CENTERS, QR_EC_BLOCKS

# ---------------------------------------------------------------------------
# 基础常量
# ---------------------------------------------------------------------------

MODE_NUMERIC = 1
MODE_ALNUM = 2
MODE_BYTE = 4
MODE_ECI = 7

_ALNUM_CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:"
_EC_INDEX = {"M": 0, "L": 1, "H": 2, "Q": 3}
_EC_BITS = {"L": 1, "M": 0, "Q": 3, "H": 2}
_EC_LEVELS = ("L", "M", "Q", "H")

# GF(256)，本原多项式 0x11D
_GF_EXP = [0] * 512
_GF_LOG = [0] * 256
_p = 1
for _i in range(255):
    _GF_EXP[_i] = _p
    _GF_LOG[_p] = _i
    _p <<= 1
    if _p & 0x100:
        _p ^= 0x11D
for _i in range(255, 512):
    _GF_EXP[_i] = _GF_EXP[_i - 255]


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _char_count_bits(mode: int, version: int) -> int:
    tier = 0 if version <= 9 else (1 if version <= 26 else 2)
    if mode == MODE_NUMERIC:
        return (10, 12, 14)[tier]
    if mode == MODE_ALNUM:
        return (9, 11, 13)[tier]
    if mode == MODE_BYTE:
        return (8, 16, 16)[tier]
    return 0


def _ec_spec(version: int, ec_level: str):
    entry = QR_EC_BLOCKS[version - 1][_EC_INDEX[ec_level]]
    total, ec_per_block, g1_count, g1_data, g2_count, g2_data = entry
    data_codewords = g1_count * g1_data + g2_count * g2_data
    return total, ec_per_block, g1_count, g1_data, g2_count, g2_data, data_codewords


def _alnum_index(cp: int) -> int:
    if cp < 128:
        return _ALNUM_CHARS.find(chr(cp))
    return -1


# ---------------------------------------------------------------------------
# 选项与样式数据结构
# ---------------------------------------------------------------------------

@dataclass
class QRGenerateOptions:
    """QR 生成基础选项，对应 iOS QCQRGenerateOptions。"""

    ec_level: str = "M"
    version: int = 0
    quiet_zone: int = 4
    pixel_size: int = 600
    min_version: int = 0
    max_version: int = 0
    mask_pattern: int = -1
    boost_error_correction: bool = False


@dataclass
class ColorFill:
    """纯色或线性渐变填充。angle 单位为度：0=左→右，90=上→下。"""

    mode: str = "solid"  # solid | gradient
    color1: Tuple[int, int, int, int] = (0, 0, 0, 255)
    color2: Tuple[int, int, int, int] = (0, 0, 0, 255)
    angle: float = 0.0


@dataclass
class QRCodeStyle:
    """可配置二维码样式，对应 iOS QCQRCodeStyle。"""

    module_shape: str = "square"       # square/rounded/circle/diamond/star/bar
    eye_frame_shape: str = "square"    # square/rounded/circle/diamond
    eye_ball_shape: str = "square"     # square/rounded/circle/diamond
    dot_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    custom_eye_colors: bool = False
    eye_frame_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    eye_ball_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    background_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (255, 255, 255, 255)))
    logo_shape: str = "rounded"        # original/rounded/circle
    logo_scale: float = 0.22           # 占整张图片边长的比例 0.08..0.32
    logo_padding: float = 0.06         # 白底留白占 Logo 区域比例 0..0.20
    logo_background: Tuple[int, int, int, int] = (255, 255, 255, 255)


def _rgba(hex_or_tuple: Union[str, Sequence[int]]) -> Tuple[int, int, int, int]:
    if isinstance(hex_or_tuple, str):
        value = hex_or_tuple.lstrip("#")
        if len(value) == 6:
            return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), 255)
        if len(value) == 8:
            return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), int(value[6:8], 16))
        raise ValueError(f"无效颜色：{hex_or_tuple}")
    values = tuple(int(v) for v in hex_or_tuple)
    return values if len(values) == 4 else (values[0], values[1], values[2], 255)


def solid(color) -> ColorFill:
    return ColorFill("solid", _rgba(color), _rgba(color), 0.0)


def gradient(color1, color2, angle: float = 0.0) -> ColorFill:
    return ColorFill("gradient", _rgba(color1), _rgba(color2), float(angle))


def _style(
    module_shape="square",
    eye_frame_shape="square",
    eye_ball_shape="square",
    dot_fill=None,
    custom_eye_colors=False,
    eye_frame_fill=None,
    eye_ball_fill=None,
    background_fill=None,
    logo_shape="rounded",
    logo_scale=0.22,
    logo_padding=0.06,
    logo_background=(255, 255, 255, 255),
) -> QRCodeStyle:
    return QRCodeStyle(
        module_shape=module_shape,
        eye_frame_shape=eye_frame_shape,
        eye_ball_shape=eye_ball_shape,
        dot_fill=dot_fill or solid((0, 0, 0)),
        custom_eye_colors=custom_eye_colors,
        eye_frame_fill=eye_frame_fill or solid((0, 0, 0)),
        eye_ball_fill=eye_ball_fill or solid((0, 0, 0)),
        background_fill=background_fill or solid((255, 255, 255)),
        logo_shape=logo_shape,
        logo_scale=logo_scale,
        logo_padding=logo_padding,
        logo_background=_rgba(logo_background),
    )


# 内置风格预设：与 Demo 的「风格模板」对应。
QR_STYLE_PRESETS: Dict[str, QRCodeStyle] = {
    "classic": _style(),
    "rounded": _style(
        module_shape="rounded", eye_frame_shape="rounded", eye_ball_shape="rounded",
        dot_fill=gradient("#111827", "#1F2937", 45),
    ),
    "ocean": _style(
        module_shape="circle", eye_frame_shape="rounded", eye_ball_shape="circle",
        dot_fill=gradient("#0EA5E9", "#2563EB", 35),
        custom_eye_colors=True,
        eye_frame_fill=gradient("#0369A1", "#1D4ED8", 35),
        eye_ball_fill=solid("#0F172A"),
        background_fill=solid("#F0F9FF"),
    ),
    "sunset": _style(
        module_shape="diamond", eye_frame_shape="rounded", eye_ball_shape="diamond",
        dot_fill=gradient("#F97316", "#DB2777", 60),
        custom_eye_colors=True,
        eye_frame_fill=gradient("#EA580C", "#BE185D", 60),
        eye_ball_fill=solid("#7C2D12"),
        background_fill=solid("#FFF7ED"),
    ),
    "forest": _style(
        module_shape="star", eye_frame_shape="circle", eye_ball_shape="circle",
        dot_fill=gradient("#059669", "#0D9488", 20),
        custom_eye_colors=True,
        eye_frame_fill=solid("#065F46"),
        eye_ball_fill=solid("#022C22"),
        background_fill=solid("#ECFDF5"),
    ),
    "violet": _style(
        module_shape="rounded", eye_frame_shape="diamond", eye_ball_shape="rounded",
        dot_fill=gradient("#7C3AED", "#C026D3", 30),
        custom_eye_colors=True,
        eye_frame_fill=gradient("#5B21B6", "#A21CAF", 30),
        eye_ball_fill=solid("#312E81"),
        background_fill=solid("#F5F3FF"),
        logo_shape="circle",
    ),
    "bars": _style(
        module_shape="bar", eye_frame_shape="rounded", eye_ball_shape="rounded",
        dot_fill=gradient("#1D4ED8", "#0891B2", 0),
        background_fill=solid("#FFFFFF"),
    ),
    "midnight": _style(
        module_shape="rounded", eye_frame_shape="rounded", eye_ball_shape="circle",
        dot_fill=gradient("#38BDF8", "#A78BFA", 40),
        custom_eye_colors=True,
        eye_frame_fill=gradient("#38BDF8", "#818CF8", 40),
        eye_ball_fill=solid("#F8FAFC"),
        background_fill=solid("#0B1020"),
        logo_shape="circle",
    ),
}


def preset_style(name: str) -> QRCodeStyle:
    """返回内置预设的副本，避免调用方修改污染常量。"""
    style = QR_STYLE_PRESETS.get(name, QR_STYLE_PRESETS["classic"])
    return replace(
        style,
        dot_fill=replace(style.dot_fill),
        eye_frame_fill=replace(style.eye_frame_fill),
        eye_ball_fill=replace(style.eye_ball_fill),
        background_fill=replace(style.background_fill),
    )


# ---------------------------------------------------------------------------
# 混合分段与纠错
# ---------------------------------------------------------------------------

def _build_segments(cps: List[int], utf8_lengths: List[int], byte_offsets: List[int], version: int):
    """与 iOS QCQRBuildOptimalSegments 一致的动态规划混合分段。"""
    n = len(cps)
    head_costs = [
        (4 + _char_count_bits(MODE_BYTE, version)) * 6,
        (4 + _char_count_bits(MODE_ALNUM, version)) * 6,
        (4 + _char_count_bits(MODE_NUMERIC, version)) * 6,
    ]
    char_modes = [[0, 0, 0] for _ in range(n)]
    right = list(head_costs)
    for i in range(n - 1, -1, -1):
        cp = cps[i]
        left = [10 ** 18, 10 ** 18, 10 ** 18]
        for right_mode in range(3):
            base = right[right_mode]
            if right_mode == 0:
                base += utf8_lengths[i] * 8 * 6
            elif right_mode == 1:
                if _alnum_index(cp) < 0:
                    continue
                base += 33
            else:
                if not (48 <= cp <= 57):
                    continue
                base += 20
            for left_mode in range(3):
                cost = base
                if left_mode != right_mode:
                    cost = (cost + 5) // 6 * 6 + head_costs[left_mode]
                if cost < left[left_mode]:
                    left[left_mode] = cost
                    char_modes[i][left_mode] = right_mode
        right = left
    prev = 0
    for m in (1, 2):
        if right[m] < right[prev]:
            prev = m
    segments = []
    run_start = 0
    i = 1
    while True:
        cur = char_modes[i][prev] if i < n else -1
        if i >= n or cur != prev:
            mode = MODE_BYTE if prev == 0 else (MODE_ALNUM if prev == 1 else MODE_NUMERIC)
            segments.append({
                "mode": mode,
                "start": run_start,
                "count": i - run_start,
                "byte_start": byte_offsets[run_start],
                "byte_length": byte_offsets[i] - byte_offsets[run_start],
            })
            if i >= n:
                break
            prev = cur
            run_start = i
        i += 1
    return segments


def _segments_bit_length(segments, version: int, needs_eci: bool) -> int:
    bits = 12 if needs_eci else 0
    for seg in segments:
        mode = seg["mode"]
        bits += 4 + _char_count_bits(mode, version)
        if mode == MODE_BYTE:
            bits += seg["byte_length"] * 8
        elif mode == MODE_NUMERIC:
            bits += (seg["count"] // 3) * 10
            rem = seg["count"] % 3
            bits += 7 if rem == 2 else (4 if rem == 1 else 0)
        else:
            bits += (seg["count"] // 2) * 11 + (6 if seg["count"] % 2 else 0)
    return bits


class _BitWriter:
    def __init__(self):
        self.bits: List[int] = []

    def append(self, value: int, length: int) -> None:
        for i in range(length - 1, -1, -1):
            self.bits.append((value >> i) & 1)

    def byte_array(self) -> List[int]:
        data = []
        for i in range(0, len(self.bits), 8):
            chunk = self.bits[i:i + 8]
            b = 0
            for bit in chunk + [0] * (8 - len(chunk)):
                b = (b << 1) | bit
            data.append(b)
        return data


def _write_segments(writer: _BitWriter, segments, cps: List[int], utf8: bytes, version: int, needs_eci: bool):
    if needs_eci:
        writer.append(MODE_ECI, 4)
        writer.append(26, 8)
    for seg in segments:
        mode = seg["mode"]
        writer.append(mode, 4)
        count_value = seg["byte_length"] if mode == MODE_BYTE else seg["count"]
        writer.append(count_value, _char_count_bits(mode, version))
        if mode == MODE_BYTE:
            for b in utf8[seg["byte_start"]:seg["byte_start"] + seg["byte_length"]]:
                writer.append(b, 8)
        elif mode == MODE_NUMERIC:
            j = seg["start"]
            end = j + seg["count"]
            while j + 3 <= end:
                v = (cps[j] - 48) * 100 + (cps[j + 1] - 48) * 10 + (cps[j + 2] - 48)
                writer.append(v, 10)
                j += 3
            rem = end - j
            if rem == 2:
                writer.append((cps[j] - 48) * 10 + (cps[j + 1] - 48), 7)
            elif rem == 1:
                writer.append(cps[j] - 48, 4)
        else:
            j = seg["start"]
            end = j + seg["count"]
            while j + 2 <= end:
                a = _alnum_index(cps[j])
                b = _alnum_index(cps[j + 1])
                writer.append(a * 45 + b, 11)
                j += 2
            if j < end:
                writer.append(_alnum_index(cps[j]), 6)


def _rs_ecc(data: Sequence[int], n_ec: int) -> List[int]:
    gen = [1]
    for i in range(n_ec):
        root = _GF_EXP[i]
        nxt = [0] * (len(gen) + 1)
        for j, g in enumerate(gen):
            nxt[j] ^= g
            nxt[j + 1] ^= _gf_mul(g, root)
        gen = nxt
    rem = [0] * n_ec
    for value in data:
        factor = value ^ rem[0]
        if n_ec > 1:
            rem = rem[1:] + [0]
        if factor:
            for j in range(n_ec):
                rem[j] ^= _gf_mul(gen[j + 1], factor)
    return rem


def _interleave(payload: List[int], version: int, ec_level: str) -> List[int]:
    total, ec_pb, g1c, g1d, g2c, g2d, data_cw = _ec_spec(version, ec_level)
    blocks: List[List[int]] = []
    pos = 0
    for _ in range(g1c):
        blocks.append(list(payload[pos:pos + g1d]))
        pos += g1d
    for _ in range(g2c):
        blocks.append(list(payload[pos:pos + g2d]))
        pos += g2d
    ecc_blocks = [_rs_ecc(block, ec_pb) for block in blocks]
    out: List[int] = []
    max_data = max(len(b) for b in blocks)
    for i in range(max_data):
        for block in blocks:
            if i < len(block):
                out.append(block[i])
    for i in range(ec_pb):
        for ecc in ecc_blocks:
            out.append(ecc[i])
    return out


# ---------------------------------------------------------------------------
# QR 矩阵构造
# ---------------------------------------------------------------------------

def _format_bits(ec_level: str, mask: int) -> int:
    data = (_EC_BITS[ec_level] << 3) | mask
    rem = data << 10
    poly = 0x537
    for i in range(14, 9, -1):
        if rem & (1 << i):
            rem ^= poly << (i - 10)
    return ((data << 10) | rem) ^ 0x5412


def _version_bits(version: int) -> int:
    rem = version << 12
    poly = 0x1F25
    for i in range(5, -1, -1):
        if rem & (1 << (i + 12)):
            rem ^= poly << i
    return (version << 12) | rem


def _apply_mask(mask: int, r: int, c: int) -> bool:
    if mask == 0:
        return (r + c) % 2 == 0
    if mask == 1:
        return r % 2 == 0
    if mask == 2:
        return c % 3 == 0
    if mask == 3:
        return (r + c) % 3 == 0
    if mask == 4:
        return (r // 2 + c // 3) % 2 == 0
    if mask == 5:
        return (r * c) % 2 + (r * c) % 3 == 0
    if mask == 6:
        return ((r * c) % 2 + (r * c) % 3) % 2 == 0
    return ((r + c) % 2 + (r * c) % 3) % 2 == 0


def _build_matrix(codewords: List[int], version: int, ec_level: str, mask: int) -> List[List[int]]:
    dim = 17 + 4 * version
    mat = [[0] * dim for _ in range(dim)]
    func = [[False] * dim for _ in range(dim)]

    def set_func(r: int, c: int, value: int):
        if 0 <= r < dim and 0 <= c < dim:
            mat[r][c] = value
            func[r][c] = True

    def draw_finder(top: int, left: int):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = top + dr, left + dc
                if 0 <= r < dim and 0 <= c < dim:
                    inside = 0 <= dr <= 6 and 0 <= dc <= 6
                    val = 0
                    if inside and (dr in (0, 6) or dc in (0, 6) or (2 <= dr <= 4 and 2 <= dc <= 4)):
                        val = 1
                    set_func(r, c, val)

    draw_finder(0, 0)
    draw_finder(0, dim - 7)
    draw_finder(dim - 7, 0)

    for i in range(8, dim - 8):
        set_func(6, i, 1 if i % 2 == 0 else 0)
        set_func(i, 6, 1 if i % 2 == 0 else 0)

    # 校正图案
    if version >= 2:
        centers = QR_ALIGNMENT_CENTERS[version - 1]
        for cr in centers:
            for cc in centers:
                if (cr < 9 and cc < 9) or (cr < 9 and cc > dim - 9) or (cr > dim - 9 and cc < 9):
                    continue
                for dr in range(-2, 3):
                    for dc in range(-2, 3):
                        val = 1 if (abs(dr) == 2 or abs(dc) == 2 or (dr == 0 and dc == 0)) else 0
                        set_func(cr + dr, cc + dc, val)

    # 版本信息区预留
    if version >= 7:
        for i in range(18):
            set_func(i // 3, dim - 11 + i % 3, 0)
            set_func(dim - 11 + i % 3, i // 3, 0)

    # 格式信息区预留 + 暗模块
    for i in range(9):
        if i != 6:
            set_func(8, i, 0)
            set_func(i, 8, 0)
    for i in range(8):
        set_func(8, dim - 1 - i, 0)
        set_func(dim - 1 - i, 8, 0)
    set_func(dim - 8, 8, 1)

    # 之字形放置数据位
    bit_index = 0
    total_bits = len(codewords) * 8
    col = dim - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(dim - 1, -1, -1) if upward else range(dim)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if func[r][c]:
                    continue
                bit = 0
                if bit_index < total_bits:
                    byte = codewords[bit_index >> 3]
                    bit = (byte >> (7 - (bit_index & 7))) & 1
                    bit_index += 1
                mat[r][c] = bit
        upward = not upward
        col -= 2

    # 掩码
    for r in range(dim):
        for c in range(dim):
            if not func[r][c] and _apply_mask(mask, r, c):
                mat[r][c] ^= 1

    # 格式信息（与 iOS QCQRBuildMatrix 相同的两份写入坐标）
    fb = _format_bits(ec_level, mask)
    f1 = [(8, 0), (8, 1), (8, 2), (8, 3), (8, 4), (8, 5), (8, 7), (8, 8),
          (7, 8), (5, 8), (4, 8), (3, 8), (2, 8), (1, 8), (0, 8)]
    f2 = [(dim - 1, 8), (dim - 2, 8), (dim - 3, 8), (dim - 4, 8), (dim - 5, 8),
          (dim - 6, 8), (dim - 7, 8), (8, dim - 8), (8, dim - 7), (8, dim - 6),
          (8, dim - 5), (8, dim - 4), (8, dim - 3), (8, dim - 2), (8, dim - 1)]
    for b in range(15):
        bit = (fb >> (14 - b)) & 1
        r1, c1 = f1[b]
        r2, c2 = f2[b]
        mat[r1][c1] = bit
        mat[r2][c2] = bit

    # 版本信息
    if version >= 7:
        vb = _version_bits(version)
        for i in range(18):
            bit = (vb >> i) & 1
            mat[i // 3][dim - 11 + i % 3] = bit
            mat[dim - 11 + i % 3][i // 3] = bit

    return mat


def _finder_penalty_count_patterns(history):
    n = history[1]
    core = n > 0 and history[2] == n and history[3] == n * 3 and history[4] == n and history[5] == n
    return (1 if core and history[0] >= n * 4 and history[6] >= n else 0) + \
           (1 if core and history[6] >= n * 4 and history[0] >= n else 0)


def _finder_penalty_add_history(run_len, history, dim):
    if history[0] == 0:
        run_len += dim
    history[1:] = history[:6]
    history[0] = run_len


def _finder_penalty_terminate(run_color, run_len, history, dim):
    if run_color:
        _finder_penalty_add_history(run_len, history, dim)
        run_len = 0
    run_len += dim
    _finder_penalty_add_history(run_len, history, dim)
    return _finder_penalty_count_patterns(history)


def _line_penalty(mat, dim, horizontal, index):
    penalty = 0
    run_color = 0
    run_len = 0
    history = [0] * 7
    for k in range(dim):
        color = mat[index][k] if horizontal else mat[k][index]
        if color == run_color:
            run_len += 1
            if run_len == 5:
                penalty += 3
            elif run_len > 5:
                penalty += 1
        else:
            _finder_penalty_add_history(run_len, history, dim)
            if not run_color:
                penalty += _finder_penalty_count_patterns(history) * 40
            run_color = color
            run_len = 1
    penalty += _finder_penalty_terminate(run_color, run_len, history, dim) * 40
    return penalty


def _penalty(mat: List[List[int]]) -> int:
    """与 iOS QCQRMatrixPenalty 逐条一致的掩码罚分。"""
    dim = len(mat)
    penalty = 0
    for r in range(dim):
        penalty += _line_penalty(mat, dim, True, r)
    for c in range(dim):
        penalty += _line_penalty(mat, dim, False, c)
    for r in range(dim - 1):
        for c in range(dim - 1):
            v = mat[r][c]
            if mat[r][c + 1] == v and mat[r + 1][c] == v and mat[r + 1][c + 1] == v:
                penalty += 3
    dark = sum(sum(row) for row in mat)
    total = dim * dim
    k = (abs(dark * 20 - total * 10) + total - 1) // total - 1
    if k < 0:
        k = 0
    penalty += k * 10
    return penalty

def encode_qr(text: str, opts: Optional[QRGenerateOptions] = None) -> dict:
    """编码文本并返回矩阵信息字典。"""
    opts = opts or QRGenerateOptions()
    if opts.ec_level not in _EC_INDEX:
        raise ValueError("纠错等级必须为 L/M/Q/H")
    if not text:
        raise ValueError("待编码文本不能为空")
    if opts.version < 0 or opts.version > 40:
        raise ValueError("version 必须为 0 或 1..40")
    if opts.quiet_zone < 0 or opts.quiet_zone > 64:
        raise ValueError("quiet_zone 必须为 0..64")
    if opts.pixel_size < 1 or opts.pixel_size > 8192:
        raise ValueError("pixel_size 必须为 1..8192")
    if opts.mask_pattern < -1 or opts.mask_pattern > 7:
        raise ValueError("mask_pattern 必须为 -1 或 0..7")

    utf8 = text.encode("utf-8")
    cps = [ord(ch) for ch in text]
    utf8_lengths = [len(ch.encode("utf-8")) for ch in text]
    byte_offsets = [0]
    for n in utf8_lengths:
        byte_offsets.append(byte_offsets[-1] + n)
    needs_eci = any(cp > 0x7F for cp in cps)
    if len(cps) > 7089:
        raise ValueError("文本超出 QR 最大容量")

    ec_level = opts.ec_level
    if opts.version > 0:
        first_v = last_v = opts.version
    else:
        min_v = opts.min_version if opts.min_version > 0 else 1
        max_v = opts.max_version if opts.max_version > 0 else 40
        if min_v > max_v:
            raise ValueError("min_version 不能大于 max_version")
        first_v, last_v = min_v, max_v

    chosen = None
    cached_bucket = -1
    cached_segments = None
    for v in range(first_v, last_v + 1):
        bucket = 0 if v <= 9 else (1 if v <= 26 else 2)
        if bucket != cached_bucket:
            cached_segments = _build_segments(cps, utf8_lengths, byte_offsets, v)
            cached_bucket = bucket
        bits = _segments_bit_length(cached_segments, v, needs_eci)
        cap = _ec_spec(v, ec_level)[6] * 8
        if bits <= cap:
            chosen = (v, cached_segments, bits)
            break
    if chosen is None:
        raise ValueError("文本超出所选版本/纠错等级容量")
    version, segments, chosen_bits = chosen

    if opts.boost_error_correction:
        rank = _EC_LEVELS.index(ec_level)
        for level in _EC_LEVELS[rank + 1:]:
            bits = _segments_bit_length(segments, version, needs_eci)
            chosen_bits = min(chosen_bits, bits)
            if chosen_bits <= _ec_spec(version, level)[6] * 8:
                ec_level = level

    data_cw = _ec_spec(version, ec_level)[6]
    cap_bits = data_cw * 8
    writer = _BitWriter()
    _write_segments(writer, segments, cps, utf8, version, needs_eci)
    remaining = cap_bits - len(writer.bits)
    if remaining > 0:
        writer.append(0, min(4, remaining))
    pad_bits = (8 - (len(writer.bits) & 7)) & 7
    if pad_bits:
        writer.append(0, pad_bits)
    payload = writer.byte_array()
    pad = [0xEC, 0x11]
    base = len(payload)
    for i in range(data_cw - base):
        payload.append(pad[i % 2])
    payload = payload[:data_cw]
    codewords = _interleave(payload, version, ec_level)
    if len(codewords) != _ec_spec(version, ec_level)[0]:
        raise RuntimeError("QR 码字交织长度异常")

    masks = [opts.mask_pattern] if opts.mask_pattern >= 0 else list(range(8))
    best = None
    for mask in masks:
        mat = _build_matrix(codewords, version, ec_level, mask)
        pen = _penalty(mat)
        if best is None or pen < best[0]:
            best = (pen, mask, mat)
    _, mask, matrix = best
    return {
        "matrix": matrix,
        "dim": len(matrix),
        "version": version,
        "ec_level": ec_level,
        "mask": mask,
        "options": opts,
    }


# ---------------------------------------------------------------------------
# 可配置样式渲染
# ---------------------------------------------------------------------------

def _is_eye(r: int, c: int, dim: int) -> bool:
    return ((r < 7 and c < 7) or (r < 7 and c >= dim - 7) or (r >= dim - 7 and c < 7))


def _color_field(fill: ColorFill, side: int, x0: int, y0: int, size: int) -> np.ndarray:
    """计算内容区每个像素的 RGBA（0..255 float）。"""
    c1 = np.array(fill.color1, dtype=np.float32)
    if fill.mode != "gradient":
        return np.broadcast_to(c1, (size, size, 4)).copy()
    c2 = np.array(fill.color2, dtype=np.float32)
    xs = (np.arange(x0, x0 + size, dtype=np.float32) + 0.5) / max(1, side) - 0.5
    ys = (np.arange(y0, y0 + size, dtype=np.float32) + 0.5) / max(1, side) - 0.5
    angle = math.radians(fill.angle)
    dx, dy = math.cos(angle), math.sin(angle)
    denom = max(1e-6, abs(dx) + abs(dy))
    proj = (ys[:, None] * dy + xs[None, :] * dx) / denom
    t = np.clip(proj + 0.5, 0.0, 1.0)[..., None]
    return c1 + (c2 - c1) * t


def _composite_region(bg: np.ndarray, x0: int, y0: int, mask: np.ndarray, color: np.ndarray) -> None:
    """将带透明度的颜色按 mask 叠到 bg 区域（straight-alpha 合成）。"""
    h, w = mask.shape
    dst = bg[y0:y0 + h, x0:x0 + w]
    src_a = (color[..., 3] / 255.0) * mask
    dst_a = dst[..., 3] / 255.0
    out_a = src_a + dst_a * (1.0 - src_a)
    safe_a = np.where(out_a > 1e-6, out_a, 1.0)
    src_rgb = color[..., :3]
    dst_rgb = dst[..., :3]
    out_rgb = (src_rgb * src_a[..., None] + dst_rgb * (dst_a * (1.0 - src_a))[..., None]) / safe_a[..., None]
    dst[..., :3] = np.where(out_a[..., None] > 1e-6, out_rgb, 0.0)
    dst[..., 3] = out_a * 255.0


def _mask_to_array(mask_img: Image.Image, size: int) -> np.ndarray:
    if mask_img.size != (size, size):
        mask_img = mask_img.resize((size, size), Image.Resampling.LANCZOS)
    return np.asarray(mask_img, dtype=np.float32) / 255.0


def _draw_star_polygon(draw: ImageDraw.ImageDraw, cx: float, cy: float, radius: float, fill=255):
    pts = []
    steps = 24
    exponent = 2.5
    for i in range(steps):
        t = 2.0 * math.pi * i / steps
        c = math.cos(t)
        s = math.sin(t)
        # 与 iOS QCQRAddModuleSubpath 的 2.5 次幂凹边四角星保持一致，避免低分辨率下星形中心采样丢失。
        x = cx + radius * math.copysign(abs(c) ** exponent, c)
        y = cy + radius * math.copysign(abs(s) ** exponent, s)
        pts.append((x, y))
    draw.polygon(pts, fill=fill)


def _draw_module_shapes(mask: Image.Image, matrix, dim: int, quiet: int, cell: int, shape: str):
    draw = ImageDraw.Draw(mask)
    ox = quiet * cell
    oy = quiet * cell
    if shape == "bar":
        # 横向圆条：按行合并连续深色模块，绘制成 height=0.62 cell 的胶囊
        bar_h = cell * 0.62
        inset_y = (cell - bar_h) / 2.0
        for r in range(dim):
            c = 0
            while c < dim:
                if _is_eye(r, c, dim) or matrix[r][c] == 0:
                    c += 1
                    continue
                start = c
                while c < dim and not _is_eye(r, c, dim) and matrix[r][c] == 1:
                    c += 1
                end = c
                x0 = ox + start * cell
                x1 = ox + end * cell
                y0 = oy + r * cell + inset_y
                y1 = y0 + bar_h
                radius = bar_h / 2.0
                draw.rounded_rectangle([x0, y0, x1 - 1, y1 - 1], radius=radius, fill=255)
        return

    for r in range(dim):
        for c in range(dim):
            if matrix[r][c] == 0 or _is_eye(r, c, dim):
                continue
            x0 = ox + c * cell
            y0 = oy + r * cell
            x1 = x0 + cell - 1
            y1 = y0 + cell - 1
            if shape == "square":
                draw.rectangle([x0, y0, x1, y1], fill=255)
            elif shape == "rounded":
                draw.rounded_rectangle([x0, y0, x1, y1], radius=max(1.0, cell * 0.24), fill=255)
            elif shape == "circle":
                inset = cell * 0.04
                draw.ellipse([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
            elif shape == "diamond":
                cx, cy = x0 + cell / 2.0, y0 + cell / 2.0
                half = cell / 2.0 - max(0.5, cell * 0.02)
                draw.polygon([(cx, cy - half), (cx + half, cy), (cx, cy + half), (cx - half, cy)], fill=255)
            elif shape == "star":
                _draw_star_polygon(draw, x0 + cell / 2.0, y0 + cell / 2.0, cell * 0.5, fill=255)
            else:
                draw.rectangle([x0, y0, x1, y1], fill=255)


def _shape_paths(draw: ImageDraw.ImageDraw, shape: str, x0, y0, x1, y1, fill=255):
    if shape == "rounded":
        radius = (x1 - x0) * 0.22
        draw.rounded_rectangle([x0, y0, x1, y1], radius=radius, fill=fill)
    elif shape == "circle":
        draw.ellipse([x0, y0, x1, y1], fill=fill)
    elif shape == "diamond":
        cx, cy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
        draw.polygon([(cx, y0), (x1, cy), (cx, y1), (x0, cy)], fill=fill)
    else:
        draw.rectangle([x0, y0, x1, y1], fill=fill)


def _draw_eye_masks(frame_mask: Image.Image, ball_mask: Image.Image, er: int, ec: int, cell: int,
                    frame_shape: str, ball_shape: str, quiet: int):
    ox = (quiet + ec) * cell
    oy = (quiet + er) * cell
    fdraw = ImageDraw.Draw(frame_mask)
    outer = [ox, oy, ox + 7 * cell - 1, oy + 7 * cell - 1]
    inner = [ox + cell, oy + cell, ox + 6 * cell - 1, oy + 6 * cell - 1]
    if frame_shape == "circle":
        inset = cell * 0.03
        outer = [outer[0] + inset, outer[1] + inset, outer[2] - inset, outer[3] - inset]
        inner = [inner[0] + inset, inner[1] + inset, inner[2] - inset, inner[3] - inset]
    elif frame_shape == "rounded":
        outer_r = cell * 1.15
        inner_r = cell * 0.65
        fdraw.rounded_rectangle(outer, radius=outer_r, fill=255)
        fdraw.rounded_rectangle(inner, radius=inner_r, fill=0)
        _draw_ball(ball_mask, ball_shape, ox, oy, cell)
        return
    elif frame_shape == "diamond":
        cx, cy = ox + 3.5 * cell, oy + 3.5 * cell
        half = 3.5 * cell - max(0.5, cell * 0.04)
        fdraw.polygon([(cx, cy - half), (cx + half, cy), (cx, cy + half), (cx - half, cy)], fill=255)
        half_in = 2.5 * cell - max(0.5, cell * 0.08)
        fdraw.polygon([(cx, cy - half_in), (cx + half_in, cy), (cx, cy + half_in), (cx - half_in, cy)], fill=0)
        _draw_ball(ball_mask, ball_shape, ox, oy, cell)
        return
    _shape_paths(fdraw, frame_shape, *outer, fill=255)
    _shape_paths(fdraw, frame_shape, *inner, fill=0)
    _draw_ball(ball_mask, ball_shape, ox, oy, cell)


def _draw_ball(ball_mask: Image.Image, shape: str, ox: float, oy: float, cell: float):
    bdraw = ImageDraw.Draw(ball_mask)
    bx0 = ox + 2 * cell
    by0 = oy + 2 * cell
    bx1 = ox + 5 * cell - 1
    by1 = oy + 5 * cell - 1
    _shape_paths(bdraw, shape, bx0, by0, bx1, by1, fill=255)


def render_qr_image(
    text: str,
    opts: Optional[QRGenerateOptions] = None,
    style: Optional[QRCodeStyle] = None,
    logo: Optional[Union[str, Path, Image.Image]] = None,
) -> Image.Image:
    """生成带花式样式的 QR 图片（RGBA，可直接保存 PNG）。"""
    opts = opts or QRGenerateOptions()
    style = style or QRCodeStyle()
    encoded = encode_qr(text, opts)
    matrix = encoded["matrix"]
    dim = encoded["dim"]
    quiet = opts.quiet_zone
    total_modules = dim + quiet * 2
    scale = max(1, opts.pixel_size // total_modules)
    content = total_modules * scale
    side = max(opts.pixel_size, content)
    offset = (side - content) // 2

    # 背景
    bg = np.zeros((side, side, 4), dtype=np.float32)
    bg[..., :] = np.array(style.background_fill.color1, dtype=np.float32)
    if style.background_fill.mode == "gradient":
        bg[..., :] = _color_field(style.background_fill, side, 0, 0, side)

    # 超采样掩码
    ss = 2 if content <= 1800 else 1
    hi_size = content * ss
    cell = scale * ss
    module_mask = Image.new("L", (hi_size, hi_size), 0)
    _draw_module_shapes(module_mask, matrix, dim, quiet, cell, style.module_shape)

    frame_mask = Image.new("L", (hi_size, hi_size), 0)
    ball_mask = Image.new("L", (hi_size, hi_size), 0)
    eyes = [(0, 0), (0, dim - 7), (dim - 7, 0)]
    for er, ec in eyes:
        _draw_eye_masks(frame_mask, ball_mask, er, ec, cell, style.eye_frame_shape, style.eye_ball_shape, quiet)

    dot_fill = style.dot_fill
    frame_fill = style.eye_frame_fill if style.custom_eye_colors else dot_fill
    ball_fill = style.eye_ball_fill if style.custom_eye_colors else dot_fill

    for mask_img, fill in (
        (module_mask, dot_fill),
        (frame_mask, frame_fill),
        (ball_mask, ball_fill),
    ):
        mask_arr = _mask_to_array(mask_img, content)
        color = _color_field(fill, side, offset, offset, content)
        _composite_region(bg, offset, offset, mask_arr, color)

    image = Image.fromarray(np.clip(bg, 0, 255).astype(np.uint8), mode="RGBA")

    # Logo（中心叠加）
    if logo is not None and style.logo_scale > 0.0:
        if isinstance(logo, (str, Path)):
            logo_img = Image.open(Path(logo).expanduser()).convert("RGBA")
        else:
            logo_img = logo.convert("RGBA")
        logo_box = max(8, int(round(side * max(0.06, min(0.35, style.logo_scale)))))
        pad = int(round(logo_box * max(0.0, min(0.25, style.logo_padding))))
        backing_side = min(side, logo_box + pad * 2)
        logo_box = backing_side - pad * 2
        center_x = side // 2
        center_y = side // 2
        back_x0 = center_x - backing_side // 2
        back_y0 = center_y - backing_side // 2
        if pad > 0 or style.logo_shape in ("rounded", "circle"):
            back_mask = Image.new("L", (backing_side * 2, backing_side * 2), 0)
            bdraw = ImageDraw.Draw(back_mask)
            if style.logo_shape == "circle":
                bdraw.ellipse([0, 0, backing_side * 2 - 1, backing_side * 2 - 1], fill=255)
            elif style.logo_shape == "rounded":
                bdraw.rounded_rectangle([0, 0, backing_side * 2 - 1, backing_side * 2 - 1],
                                        radius=backing_side * 0.42, fill=255)
            else:
                bdraw.rectangle([0, 0, backing_side * 2 - 1, backing_side * 2 - 1], fill=255)
            back_mask = back_mask.resize((backing_side, backing_side), Image.Resampling.LANCZOS)
            back_arr = np.asarray(back_mask, dtype=np.float32) / 255.0
            back_color = np.broadcast_to(np.array(style.logo_background, dtype=np.float32),
                                         (backing_side, backing_side, 4)).copy()
            _composite_region(bg, back_x0, back_y0, back_arr, back_color)
        # logo 按比例 contain 到内部区域
        logo_img.thumbnail((logo_box, logo_box), Image.Resampling.LANCZOS)
        lw, lh = logo_img.size
        lx = center_x - lw // 2
        ly = center_y - lh // 2
        logo_mask = Image.new("L", (lw * 2, lh * 2), 0)
        ldraw = ImageDraw.Draw(logo_mask)
        if style.logo_shape == "circle":
            ldraw.ellipse([0, 0, lw * 2 - 1, lh * 2 - 1], fill=255)
        elif style.logo_shape == "rounded":
            ldraw.rounded_rectangle([0, 0, lw * 2 - 1, lh * 2 - 1], radius=min(lw, lh) * 0.42, fill=255)
        else:
            ldraw.rectangle([0, 0, lw * 2 - 1, lh * 2 - 1], fill=255)
        logo_mask = logo_mask.resize((lw, lh), Image.Resampling.LANCZOS)
        l_arr = np.asarray(logo_img, dtype=np.float32)
        l_alpha = np.asarray(logo_mask, dtype=np.float32) / 255.0
        l_arr[..., 3] *= l_alpha
        _composite_region(bg, lx, ly, np.ones((lh, lw), dtype=np.float32), l_arr)

    return Image.fromarray(np.clip(bg, 0, 255).astype(np.uint8), mode="RGBA")


def render_qr_preview(text: str, opts: Optional[QRGenerateOptions] = None,
                      style: Optional[QRCodeStyle] = None,
                      logo: Optional[Union[str, Path, Image.Image]] = None,
                      max_side: int = 360) -> Image.Image:
    """生成适合界面预览的小图（像素尺寸不超过 max_side）。"""
    opts = replace(opts or QRGenerateOptions())
    base = encode_qr(text, replace(opts, pixel_size=max(120, min(max_side, 600))))
    total = base["dim"] + opts.quiet_zone * 2
    opts.pixel_size = min(max_side, max(total * 4, max_side))
    return render_qr_image(text, opts, style, logo)