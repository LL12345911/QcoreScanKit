"""QR Code(Model 2) 编码与可配置花式样式渲染（Python 移植版）。

编码部分对齐 iOS `QCQREncode.h`：Numeric / Alphanumeric / Byte 混合分段、ECI 26、
Reed-Solomon 分块交织、8 种掩码罚分自动选择、版本与纠错自动提升。
渲染部分提供草料式可配置样式：14 种码点形状、13 种码眼样式、纯色 / 线性渐变 /
径向渐变 / 前景图填充、码眼自定义内外颜色、码背景、码边距、Logo 形状/圆角/大小/底色与
阴影留白，以及 8 套内置风格预设。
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

# 与 iOS QCQRModuleShape 对齐的可选码点形状（14 种）及兼容别名。
MODULE_SHAPES = [
    ("普通", "square"),
    ("液化", "liquid"),
    ("圆液化", "liquid_round"),
    ("条纹", "stripe"),
    ("横条纹", "hstripe"),
    ("竖条纹", "vstripe"),
    ("瓷砖", "tile"),
    ("大圆点", "circle"),
    ("小圆点", "dot_small"),
    ("粗星形", "star"),
    ("细星形", "star_thin"),
    ("网格", "grid"),
    ("菱形", "diamond"),
    ("小方点", "dot_square"),
]

# 与 iOS QCQREyeShape 对齐的码眼组合样式：key -> (label, frame_shape, ball_shape)。
EYE_STYLE_PRESETS = [
    ("square", "方正", "square", "square"),
    ("rounded", "圆角", "rounded", "circle"),
    ("rounded_bold", "粗圆角", "rounded_bold", "rounded_bold"),
    ("rounded_medium", "中圆角", "rounded_medium", "rounded_medium"),
    ("rounded_thin", "细圆角", "rounded_thin", "rounded_thin"),
    ("circle_bold", "粗圆形", "circle_bold", "circle_bold"),
    ("circle_thin", "细圆形", "circle_thin", "circle_thin"),
    ("diamond", "菱形", "circle_bold", "diamond"),
    ("star", "星形", "circle_bold", "star"),
    ("bubble", "气泡", "bubble", "bubble"),
    ("eye", "眼睛", "eye", "eye"),
    ("single_rounded", "单圆角", "single_rounded", "single_rounded"),
    ("four_eye", "四码眼", "four_eye", "four_eye"),
]
EYE_SHAPE_OPTIONS = [(label, key) for key, label, _frame, _ball in EYE_STYLE_PRESETS]
# 码眼外框 / 内点可单独配置的形状选项（与 QCQREyeShape 全部枚举对齐，供高级接口和隐藏兼容下拉框使用）。
EYE_SHAPE_CHOICES = [
    ("方正", "square"),
    ("圆角", "rounded"),
    ("粗圆角", "rounded_bold"),
    ("中圆角", "rounded_medium"),
    ("细圆角", "rounded_thin"),
    ("圆形", "circle"),
    ("粗圆形", "circle_bold"),
    ("细圆形", "circle_thin"),
    ("菱形", "diamond"),
    ("星形", "star"),
    ("气泡", "bubble"),
    ("眼睛", "eye"),
    ("单圆角", "single_rounded"),
    ("四码眼", "four_eye"),
]
EYE_STYLE_BY_KEY = {
    key: (label, frame, ball) for key, label, frame, ball in EYE_STYLE_PRESETS
}
EYE_STYLE_FRAME_BALL = {
    key: (frame, ball) for key, _label, frame, ball in EYE_STYLE_PRESETS
}

# 14 种前景图内置图案（与 iOS 内置图案顺序一致）。
FOREGROUND_PATTERNS = [
    ("蓝色光晕", "blue_glow"),
    ("深蓝旋涡", "navy_swirl"),
    ("蓝色菱形", "blue_diamond"),
    ("蓝色圆环", "blue_ring"),
    ("青色波浪", "teal_waves"),
    ("绿色曲线", "green_curves"),
    ("橄榄圆点", "olive_circles"),
    ("落日光晕", "sunset_glow"),
    ("橙红渐变", "orange_red"),
    ("橙青斜纹", "orange_teal"),
    ("绿橙斜纹", "green_orange"),
    ("红蓝对角", "red_blue"),
    ("红色几何", "red_geo"),
    ("深蓝纹理", "navy_texture"),
]

# 与参考样式面板一致的常用色板（十六进制）。
COLOR_PALETTE = [
    "#000000", "#1F2A44", "#1B4DB1", "#2E6BE6", "#3B82F6", "#60A5FA",
    "#0F766E", "#0D9488", "#16A34A", "#65A30D", "#334155", "#6B7280",
    "#7C2D12", "#EA580C", "#F97316", "#991B1B", "#B91C1C", "#E11D48",
    "#F43F5E", "#F59E0B", "#92400E", "#78350F", "#9CA3AF", "#E5E7EB",
    "#FFFFFF",
]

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
    """纯色 / 线性渐变 / 径向渐变 / 前景图填充。

    angle 单位为度：0=左→右，90=上→下；mode 为 radial 时表示中心向外径向渐变；
    mode 为 image 时优先使用 image（PIL.Image / 路径），否则使用 pattern 指定的内置图案。
    """

    mode: str = "solid"  # solid | gradient | radial | image
    color1: Tuple[int, int, int, int] = (0, 0, 0, 255)
    color2: Tuple[int, int, int, int] = (0, 0, 0, 255)
    angle: float = 0.0
    pattern: Optional[int] = None
    image: Any = None


@dataclass
class QRCodeStyle:
    """可配置二维码样式，对应 iOS QCQRCodeStyle。"""

    module_shape: str = "square"       # 14 种码点形状，键见 MODULE_SHAPES
    eye_frame_shape: str = "square"    # 码眼外框形状，键见 EYE_SHAPE_OPTIONS
    eye_ball_shape: str = "square"     # 码眼内点形状，键见 EYE_SHAPE_OPTIONS
    dot_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    custom_eye_colors: bool = False
    eye_frame_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    eye_ball_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (0, 0, 0, 255)))
    background_fill: ColorFill = field(default_factory=lambda: ColorFill("solid", (255, 255, 255, 255)))
    logo_shape: str = "rounded"        # original/rounded/circle
    logo_corner_radius: float = 0.42   # 圆角占短边比例 0..0.5，仅 logo_shape="rounded" 生效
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


def radial_gradient(color1, color2) -> ColorFill:
    """中心 color1 → 边缘 color2 的径向渐变。"""
    return ColorFill("radial", _rgba(color1), _rgba(color2), 0.0)


def foreground(pattern: Optional[int] = None, image: Any = None,
               fallback=(46, 107, 230, 255)) -> ColorFill:
    """前景图填充：pattern 为 0..13 内置图案，或 image 为自定义 PIL 图片/路径。"""
    return ColorFill("image", _rgba(fallback), _rgba(fallback), 0.0,
                     None if pattern is None else int(pattern), image)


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
    logo_corner_radius=0.42,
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
        logo_corner_radius=logo_corner_radius,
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


def _pattern_field(index: int, side: int, x0: int, y0: int, size: int) -> np.ndarray:
    """按归一化坐标生成 14 种内置前景图之一（RGBA，0..255 float）。"""
    xs = (np.arange(x0, x0 + size, dtype=np.float32) + 0.5) / max(1, side)
    ys = (np.arange(y0, y0 + size, dtype=np.float32) + 0.5) / max(1, side)
    u = np.broadcast_to(xs[None, :], (size, size))
    v = np.broadcast_to(ys[:, None], (size, size))
    out = np.zeros((size, size, 4), dtype=np.float32)
    out[..., 3] = 255.0

    def rgb(hex_color):
        return np.array(_rgba(hex_color)[:3], dtype=np.float32)

    def blend(c1, c2, t):
        tt = np.clip(t, 0.0, 1.0)[..., None]
        out[..., :3] = c1 + (c2 - c1) * tt

    def three(c1, c2, c3, t):
        tt = np.clip(t, 0.0, 1.0)
        t2 = np.clip(tt * 2.0, 0.0, 1.0)[..., None]
        t3 = np.clip(tt * 2.0 - 1.0, 0.0, 1.0)[..., None]
        out[..., :3] = np.where(tt[..., None] < 0.5,
                                c1 + (c2 - c1) * t2,
                                c2 + (c3 - c2) * t3)

    idx = int(index) % len(FOREGROUND_PATTERNS)
    if idx == 0:  # 蓝色光晕
        d = np.sqrt((u - 0.5) ** 2 + (v - 0.48) ** 2) / 0.62
        blend(rgb("#1E7BFF"), rgb("#062B63"), d)
    elif idx == 1:  # 深蓝旋涡
        r = np.sqrt((u - 0.5) ** 2 + (v - 0.5) ** 2)
        ang = np.arctan2(v - 0.5, u - 0.5)
        t = 0.5 + 0.5 * np.sin(ang * 3.0 + r * 12.0)
        blend(rgb("#061422"), rgb("#174A66"), t * 0.75)
    elif idx == 2:  # 蓝色菱形
        d = np.abs(u - 0.5) + np.abs(v - 0.5)
        band = (np.floor(d * 9.0) % 3.0) / 2.0
        three(rgb("#0553B8"), rgb("#0A84E8"), rgb("#063B86"), band)
    elif idx == 3:  # 蓝色圆环
        out[..., :3] = rgb("#18406E")
        d = np.sqrt((u - 0.5) ** 2 + (v - 0.5) ** 2)
        ring = np.clip(1.0 - np.abs(d - 0.28) / 0.09, 0.0, 1.0)
        outer = np.clip(1.0 - np.abs(d - 0.47) / 0.025, 0.0, 1.0) * 0.55
        blend(rgb("#18406E"), rgb("#58AEFF"), np.maximum(ring, outer))
    elif idx == 4:  # 青色波浪
        t = 0.5 + 0.5 * np.sin((u * 2.2 + v * 1.1 + 0.14 * np.sin(v * 9.0)) * 6.283 * 1.6)
        blend(rgb("#2AA198"), rgb("#126B66"), t * 0.85 + v * 0.15)
    elif idx == 5:  # 绿色曲线
        t = 0.5 + 0.5 * np.sin((u * 1.3 - v * 1.1) * 6.283 * 2.0 + 0.7)
        three(rgb("#6FC49A"), rgb("#2C8C63"), rgb("#164C37"), t)
    elif idx == 6:  # 橄榄圆点
        out[..., :3] = rgb("#33441A")
        circles = [
            (0.22, 0.24, 0.20), (0.64, 0.18, 0.16), (0.40, 0.56, 0.21),
            (0.80, 0.62, 0.18), (0.56, 0.84, 0.14), (0.12, 0.78, 0.15),
        ]
        mask = np.zeros((size, size), dtype=np.float32)
        for cx, cy, rr in circles:
            dd = np.sqrt((u - cx) ** 2 + (v - cy) ** 2)
            mask = np.maximum(mask, np.clip((rr - dd) / 0.015, 0.0, 1.0))
        blend(rgb("#33441A"), rgb("#9BB248"), mask)
    elif idx == 7:  # 落日光晕
        d = np.sqrt((u - 0.5) ** 2 + (v - 0.48) ** 2) / 0.62
        three(rgb("#FFD166"), rgb("#FB5607"), rgb("#9D1B1B"), d)
    elif idx == 8:  # 橙红渐变
        blend(rgb("#FFB703"), rgb("#D62828"), (u * 0.35 + v * 0.65))
    elif idx == 9:  # 橙青斜纹
        sband = np.mod(u + v, 0.34) < 0.17
        blend(rgb("#E76F51"), rgb("#2A9D8F"), sband.astype(np.float32))
    elif idx == 10:  # 绿橙斜纹
        sband = np.mod(u - v + 1.0, 0.32) < 0.16
        blend(rgb("#F4A261"), rgb("#2A9D8F"), sband.astype(np.float32))
    elif idx == 11:  # 红蓝对角
        blend(rgb("#D7263D"), rgb("#1B3B8B"), (u + v) * 0.5)
    elif idx == 12:  # 红色几何
        band = (np.floor((u * 1.3 + v * 0.7) * 6.0) % 3.0) / 2.0
        three(rgb("#C1121F"), rgb("#F77F00"), rgb("#6A040F"), band)
    else:  # 深蓝纹理
        base = rgb("#0B1F33")
        variation = (np.sin(u * 48.0) * np.cos(v * 48.0) + 1.0) * 0.5
        blend(base, rgb("#163A55"), variation * 0.65)
    return out


def _color_field(fill: ColorFill, side: int, x0: int, y0: int, size: int) -> np.ndarray:
    """计算内容区每个像素的 RGBA（0..255 float）。"""
    if fill.mode == "image":
        if fill.image is not None:
            try:
                img = fill.image
                if isinstance(img, (str, Path)):
                    img = Image.open(Path(img).expanduser())
                img = img.convert("RGBA")
                if img.size != (side, side):
                    img = img.resize((side, side), Image.Resampling.LANCZOS)
                arr = np.asarray(img, dtype=np.float32)
                return arr[y0:y0 + size, x0:x0 + size].copy()
            except Exception:  # noqa: BLE001
                c1 = np.array(fill.color1, dtype=np.float32)
                return np.broadcast_to(c1, (size, size, 4)).copy()
        if fill.pattern is not None:
            return _pattern_field(fill.pattern, side, x0, y0, size)
        c1 = np.array(fill.color1, dtype=np.float32)
        return np.broadcast_to(c1, (size, size, 4)).copy()
    c1 = np.array(fill.color1, dtype=np.float32)
    if fill.mode == "solid":
        return np.broadcast_to(c1, (size, size, 4)).copy()
    c2 = np.array(fill.color2, dtype=np.float32)
    xs = (np.arange(x0, x0 + size, dtype=np.float32) + 0.5) / max(1, side) - 0.5
    ys = (np.arange(y0, y0 + size, dtype=np.float32) + 0.5) / max(1, side) - 0.5
    if fill.mode == "radial":
        dist = np.sqrt(xs[None, :] ** 2 + ys[:, None] ** 2) / 0.70710678
        t = np.clip(dist, 0.0, 1.0)[..., None]
        return c1 + (c2 - c1) * t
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


def _draw_star_polygon(draw: ImageDraw.ImageDraw, cx: float, cy: float, radius: float, fill=255,
                       exponent: float = 2.5):
    pts = []
    steps = 24
    for i in range(steps):
        t = 2.0 * math.pi * i / steps
        c = math.cos(t)
        s = math.sin(t)
        # 与 iOS QCQRAddModuleSubpath 的 2.5 次幂凹边四角星保持一致，避免低分辨率下星形中心采样丢失。
        x = cx + radius * math.copysign(abs(c) ** exponent, c)
        y = cy + radius * math.copysign(abs(s) ** exponent, s)
        pts.append((x, y))
    draw.polygon(pts, fill=fill)


def _shape_inset(shape: str) -> float:
    return {
        "square": 0.0,
        "rounded": 0.0,
        "liquid": 0.04,
        "liquid_round": 0.0,
        "stripe": 0.08,
        "hstripe": 0.08,
        "vstripe": 0.08,
        "tile": 0.11,
        "circle": 0.08,
        "dot_small": 0.22,
        "star": 0.0,
        "star_thin": 0.06,
        "grid": 0.16,
        "diamond": 0.02,
        "dot_square": 0.24,
        "bar": 0.0,
    }.get(shape, 0.0)


def _draw_module_shapes(mask: Image.Image, matrix, dim: int, quiet: int, cell: int, shape: str):
    """绘制数据码点蒙版，几何与 iOS QCQRAddModuleSubpath 对齐。"""
    draw = ImageDraw.Draw(mask)
    ox = quiet * cell
    oy = quiet * cell

    def dark(r: int, c: int) -> bool:
        return 0 <= r < dim and 0 <= c < dim and matrix[r][c] == 1 and not _is_eye(r, c, dim)

    if shape == "bar":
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
                draw.rounded_rectangle([x0, y0, x1 - 1, y0 + bar_h - 1],
                                       radius=bar_h / 2.0, fill=255)
        return

    if shape in ("liquid", "liquid_round"):
        # 先画与右侧/下方深色模块的圆角连接，再画模块主体，形成粘连液态效果。
        connect_w = max(1, int(round(cell * 0.62)))
        for r in range(dim):
            for c in range(dim):
                if not dark(r, c):
                    continue
                cx = ox + (c + 0.5) * cell
                cy = oy + (r + 0.5) * cell
                if dark(r, c + 1):
                    draw.line([cx, cy, cx + cell, cy], fill=255, width=connect_w)
                if dark(r + 1, c):
                    draw.line([cx, cy, cx, cy + cell], fill=255, width=connect_w)
                if dark(r, c + 1):
                    draw.ellipse([cx + cell - connect_w / 2, cy - connect_w / 2,
                                  cx + cell + connect_w / 2, cy + connect_w / 2], fill=255)
                if dark(r + 1, c):
                    draw.ellipse([cx - connect_w / 2, cy + cell - connect_w / 2,
                                  cx + connect_w / 2, cy + cell + connect_w / 2], fill=255)
        for r in range(dim):
            for c in range(dim):
                if not dark(r, c):
                    continue
                x0 = ox + c * cell
                y0 = oy + r * cell
                x1 = x0 + cell - 1
                y1 = y0 + cell - 1
                cx, cy = x0 + cell / 2.0, y0 + cell / 2.0
                if shape == "liquid":
                    kind = (r * 7 + c * 13) % 3
                    if kind == 0:
                        draw.rounded_rectangle([x0, y0, x1, y1], radius=cell * 0.36, fill=255)
                    elif kind == 1:
                        inset = cell * 0.04
                        draw.ellipse([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
                    else:
                        draw.rounded_rectangle([x0, y0, x1, y1],
                                               radius=cell * 0.22, fill=255)
                else:
                    radius = cell * 0.55
                    draw.ellipse([cx - radius, cy - radius, cx + radius, cy + radius], fill=255)
        return

    for r in range(dim):
        for c in range(dim):
            if not dark(r, c):
                continue
            x0 = ox + c * cell
            y0 = oy + r * cell
            cx, cy = x0 + cell / 2.0, y0 + cell / 2.0
            inset = cell * _shape_inset(shape)
            x1 = x0 + cell - 1
            y1 = y0 + cell - 1
            if shape == "square":
                draw.rectangle([x0, y0, x1, y1], fill=255)
            elif shape == "grid":
                # 网格：模块主体内缩成小方块，再由细连接条搭出网格骨架。
                draw.rectangle([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
            elif shape == "rounded":
                draw.rounded_rectangle([x0, y0, x1, y1], radius=max(1.0, cell * 0.24), fill=255)
            elif shape == "circle":
                draw.ellipse([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
            elif shape == "dot_small":
                draw.ellipse([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
            elif shape == "dot_square":
                draw.rectangle([x0 + inset, y0 + inset, x1 - inset, y1 - inset], fill=255)
            elif shape == "diamond":
                half = cell / 2.0 - max(0.5, cell * 0.02)
                draw.polygon([(cx, cy - half), (cx + half, cy), (cx, cy + half), (cx - half, cy)],
                             fill=255)
            elif shape == "star":
                _draw_star_polygon(draw, cx, cy, cell * 0.5, fill=255, exponent=2.5)
            elif shape == "star_thin":
                _draw_star_polygon(draw, cx, cy, cell * 0.48, fill=255, exponent=2.9)
            elif shape == "tile":
                draw.rounded_rectangle([x0 + inset, y0 + inset, x1 - inset, y1 - inset],
                                       radius=cell * 0.24, fill=255)
            elif shape in ("stripe", "hstripe", "vstripe"):
                if shape == "hstripe":
                    horiz = True
                elif shape == "vstripe":
                    horiz = False
                else:
                    horiz = ((r * 5 + c * 3) % 3) == 0
                if horiz:
                    bw, bh = cell * 0.78, cell * 0.38
                else:
                    bw, bh = cell * 0.38, cell * 0.78
                bx0, by0 = cx - bw / 2.0, cy - bh / 2.0
                draw.rounded_rectangle([bx0, by0, bx0 + bw - 1, by0 + bh - 1],
                                       radius=min(bw, bh) / 2.0, fill=255)
            else:
                draw.rectangle([x0, y0, x1, y1], fill=255)
    if shape == "grid":
        # 网格：相邻深色模块之间补细连接条，中心保持实心确保可采样。
        bar = max(1, int(round(cell * 0.24)))
        for r in range(dim):
            for c in range(dim):
                if not dark(r, c):
                    continue
                cx = ox + (c + 0.5) * cell
                cy = oy + (r + 0.5) * cell
                if dark(r, c + 1):
                    draw.rectangle([cx, cy - bar / 2.0, cx + cell, cy + bar / 2.0], fill=255)
                if dark(r + 1, c):
                    draw.rectangle([cx - bar / 2.0, cy, cx + bar / 2.0, cy + cell], fill=255)


def _rrect_points(x0: float, y0: float, x1: float, y1: float,
                  tl: float, tr: float, br: float, bl: float, steps: int = 8):
    """生成可分别指定四角圆角半径的矩形轮廓点。"""
    w, h = x1 - x0, y1 - y0
    limit = min(w, h) / 2.0
    tl, tr, br, bl = (min(max(0.0, r), limit) for r in (tl, tr, br, bl))
    pts = []
    corners = [
        (x0 + tl, y0 + tl, tl, 180.0, 270.0),
        (x1 - tr, y0 + tr, tr, 270.0, 360.0),
        (x1 - br, y1 - br, br, 0.0, 90.0),
        (x0 + bl, y1 - bl, bl, 90.0, 180.0),
    ]
    for cx, cy, radius, start_deg, end_deg in corners:
        if radius <= 1e-6:
            pts.append((cx, cy))
            continue
        for i in range(steps + 1):
            ang = math.radians(start_deg + (end_deg - start_deg) * i / steps)
            pts.append((cx + radius * math.cos(ang), cy + radius * math.sin(ang)))
    return pts


def _orient_eye_radii(radii, mirror_h: bool, mirror_v: bool):
    """码眼按方位镜像：右列水平翻转、下行垂直翻转（基准为左上码眼朝向）。"""
    tl, tr, br, bl = radii
    if mirror_h:
        tl, tr = tr, tl
        bl, br = br, bl
    if mirror_v:
        tl, bl = bl, tl
        tr, br = br, tr
    return tl, tr, br, bl


def _rrect_draw(draw: ImageDraw.ImageDraw, box, radii, fill: int = 255):
    x0, y0, x1, y1 = box
    tl, tr, br, bl = radii
    draw.polygon(_rrect_points(x0, y0, x1, y1, tl, tr, br, bl), fill=fill)


def _shape_paths(draw: ImageDraw.ImageDraw, shape: str, x0, y0, x1, y1, fill=255):
    w, h = x1 - x0, y1 - y0
    if shape == "rounded":
        _rrect_draw(draw, (x0, y0, x1, y1), (w * 0.22,) * 4, fill)
    elif shape == "circle":
        draw.ellipse([x0, y0, x1, y1], fill=fill)
    elif shape == "diamond":
        cx, cy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
        draw.polygon([(cx, y0), (x1, cy), (cx, y1), (x0, cy)], fill=fill)
    else:
        draw.rectangle([x0, y0, x1, y1], fill=fill)


def _draw_eye_shape(draw: ImageDraw.ImageDraw, shape: str, box, fill: int = 255,
                    mirror_h: bool = False, mirror_v: bool = False):
    """绘制码眼内点（3×3 或四码眼小方点）；气泡/眼睛/单圆角按码眼方位镜像。"""
    x0, y0, x1, y1 = box
    w, h = x1 - x0, y1 - y0
    c = min(w, h)
    if shape == "square":
        draw.rectangle(box, fill=fill)
    elif shape == "rounded":
        _rrect_draw(draw, box, (c * 0.22,) * 4, fill)
    elif shape == "rounded_bold":
        _rrect_draw(draw, box, (c * 0.34,) * 4, fill)
    elif shape == "rounded_medium":
        _rrect_draw(draw, box, (c * 0.26,) * 4, fill)
    elif shape == "rounded_thin":
        _rrect_draw(draw, box, (c * 0.18,) * 4, fill)
    elif shape in ("circle", "circle_bold", "circle_thin"):
        draw.ellipse(box, fill=fill)
    elif shape == "bubble":
        radii = _orient_eye_radii((c * 0.30, c * 0.06, c * 0.30, c * 0.30), mirror_h, mirror_v)
        _rrect_draw(draw, box, radii, fill)
    elif shape == "eye":
        radii = _orient_eye_radii((0.0, c * 0.30, 0.0, c * 0.30), mirror_h, mirror_v)
        _rrect_draw(draw, box, radii, fill)
    elif shape == "single_rounded":
        radii = _orient_eye_radii((c * 0.30, 0.0, 0.0, 0.0), mirror_h, mirror_v)
        _rrect_draw(draw, box, radii, fill)
    elif shape == "diamond":
        cx, cy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
        draw.polygon([(cx, y0), (x1, cy), (cx, y1), (x0, cy)], fill=fill)
    elif shape == "star":
        _draw_star_polygon(draw, (x0 + x1) / 2.0, (y0 + y1) / 2.0, c * 0.5, fill=fill, exponent=2.6)
    elif shape == "four_eye":
        draw.rectangle(box, fill=fill)
    else:
        draw.rectangle(box, fill=fill)


def _draw_eye_masks(frame_mask: Image.Image, ball_mask: Image.Image, er: int, ec: int, cell: int,
                    frame_shape: str, ball_shape: str, quiet: int,
                    mirror_h: Optional[bool] = None, mirror_v: Optional[bool] = None):
    """绘制码眼外框（outer - inner 镂空）与内点。"""
    ox = (quiet + ec) * cell
    oy = (quiet + er) * cell
    if mirror_h is None:
        mirror_h = ec > 0
    if mirror_v is None:
        mirror_v = er > 0
    fdraw = ImageDraw.Draw(frame_mask)
    bdraw = ImageDraw.Draw(ball_mask)
    outer = (ox, oy, ox + 7 * cell - 1, oy + 7 * cell - 1)
    inner = (ox + cell, oy + cell, ox + 6 * cell - 1, oy + 6 * cell - 1)
    cx, cy = ox + 3.5 * cell, oy + 3.5 * cell

    def draw_frame_shape(shape: str, box, fill: int = 255):
        x0, y0, x1, y1 = box
        w, h = x1 - x0, y1 - y0
        if shape in ("square", "four_eye"):
            fdraw.rectangle(box, fill=fill)
        elif shape == "rounded":
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, cell * 1.15, cell * 1.15,
                                        cell * 1.15, cell * 1.15), fill=fill)
        elif shape == "rounded_bold":
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, cell * 1.55, cell * 1.55,
                                        cell * 1.55, cell * 1.55), fill=fill)
        elif shape == "rounded_medium":
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, cell * 1.15, cell * 1.15,
                                        cell * 1.15, cell * 1.15), fill=fill)
        elif shape == "rounded_thin":
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, cell * 0.85, cell * 0.85,
                                        cell * 0.85, cell * 0.85), fill=fill)
        elif shape in ("circle", "circle_bold", "circle_thin"):
            fdraw.ellipse(box, fill=fill)
        elif shape == "diamond":
            half = w / 2.0
            fdraw.polygon([(cx, cy - half), (cx + half, cy), (cx, cy + half), (cx - half, cy)], fill=fill)
        elif shape == "star":
            _draw_star_polygon(fdraw, cx, cy, w / 2.0, fill=fill, exponent=2.5)
        elif shape == "bubble":
            radii = _orient_eye_radii((cell * 1.85, cell * 0.15, cell * 1.85, cell * 1.85),
                                      mirror_h, mirror_v)
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, *radii), fill=fill)
        elif shape == "eye":
            radii = _orient_eye_radii((0.0, cell * 1.85, 0.0, cell * 1.85), mirror_h, mirror_v)
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, *radii), fill=fill)
        elif shape == "single_rounded":
            radii = _orient_eye_radii((cell * 1.85, 0.0, 0.0, 0.0), mirror_h, mirror_v)
            fdraw.polygon(_rrect_points(x0, y0, x1, y1, *radii), fill=fill)
        else:
            fdraw.rectangle(box, fill=fill)

    # 外框与内孔按形状绘制，使用按码眼单元格比例缩放的内外盒。
    inset_table = {
        "rounded": 1.0, "rounded_bold": 1.35, "rounded_medium": 1.05,
        "rounded_thin": 0.72, "circle": 1.0, "circle_bold": 1.15,
        "circle_thin": 0.65, "diamond": 1.0, "star": 1.05,
        "bubble": 1.0, "eye": 1.05, "single_rounded": 1.0,
        "four_eye": 1.0,
    }
    inset = cell * inset_table.get(frame_shape, 1.0)
    inner_box = (ox + inset, oy + inset, ox + 7 * cell - 1 - inset, oy + 7 * cell - 1 - inset)
    draw_frame_shape(frame_shape, outer, 255)
    # 内孔单独重算圆角/形状，避免简单缩放矩形导致圆角失真
    ix0, iy0, ix1, iy1 = inner_box
    inner_shape = frame_shape
    if frame_shape == "rounded":
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, cell * 0.65, cell * 0.65,
                                    cell * 0.65, cell * 0.65), fill=0)
    elif frame_shape == "rounded_bold":
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, cell * 1.0, cell * 1.0,
                                    cell * 1.0, cell * 1.0), fill=0)
    elif frame_shape == "rounded_medium":
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, cell * 0.72, cell * 0.72,
                                    cell * 0.72, cell * 0.72), fill=0)
    elif frame_shape == "rounded_thin":
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, cell * 0.5, cell * 0.5,
                                    cell * 0.5, cell * 0.5), fill=0)
    elif frame_shape in ("circle", "circle_bold", "circle_thin"):
        fdraw.ellipse(inner_box, fill=0)
    elif frame_shape == "diamond":
        hw = (ix1 - ix0) / 2.0
        icx, icy = (ix0 + ix1) / 2.0, (iy0 + iy1) / 2.0
        fdraw.polygon([(icx, icy - hw), (icx + hw, icy), (icx, icy + hw), (icx - hw, icy)], fill=0)
    elif frame_shape == "star":
        _draw_star_polygon(fdraw, (ix0 + ix1) / 2.0, (iy0 + iy1) / 2.0,
                           (ix1 - ix0) / 2.0, fill=0, exponent=2.5)
    elif frame_shape == "bubble":
        radii = _orient_eye_radii((cell * 1.0, cell * 0.10, cell * 1.0, cell * 1.0),
                                  mirror_h, mirror_v)
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, *radii), fill=0)
    elif frame_shape == "eye":
        radii = _orient_eye_radii((0.0, cell * 1.0, 0.0, cell * 1.0), mirror_h, mirror_v)
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, *radii), fill=0)
    elif frame_shape == "single_rounded":
        radii = _orient_eye_radii((cell * 1.0, 0.0, 0.0, 0.0), mirror_h, mirror_v)
        fdraw.polygon(_rrect_points(ix0, iy0, ix1, iy1, *radii), fill=0)
    else:
        fdraw.rectangle(inner_box, fill=0)

    # 内点：3×3 区域；四码眼使用更小方点。
    ball_box = (ox + 2 * cell, oy + 2 * cell, ox + 5 * cell - 1, oy + 5 * cell - 1)
    if ball_shape == "four_eye":
        ball_box = (ox + 2.3 * cell, oy + 2.3 * cell, ox + 4.7 * cell - 1, oy + 4.7 * cell - 1)
    _draw_eye_shape(bdraw, ball_shape, ball_box, 255, mirror_h=mirror_h, mirror_v=mirror_v)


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
        # Logo / 底色圆角比例占短边：0=直角，0.5=半圆（圆形），与 iOS 端保持一致。
        radius_ratio = float(style.logo_corner_radius)
        if not math.isfinite(radius_ratio):
            radius_ratio = 0.42
        radius_ratio = max(0.0, min(0.5, radius_ratio))
        if pad > 0 or style.logo_shape in ("rounded", "circle"):
            back_mask = Image.new("L", (backing_side * 2, backing_side * 2), 0)
            bdraw = ImageDraw.Draw(back_mask)
            if style.logo_shape == "circle":
                bdraw.ellipse([0, 0, backing_side * 2 - 1, backing_side * 2 - 1], fill=255)
            elif style.logo_shape == "rounded":
                bdraw.rounded_rectangle([0, 0, backing_side * 2 - 1, backing_side * 2 - 1],
                                        radius=backing_side * 2 * radius_ratio, fill=255)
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
            ldraw.rounded_rectangle([0, 0, lw * 2 - 1, lh * 2 - 1],
                                    radius=min(lw, lh) * 2 * radius_ratio, fill=255)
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