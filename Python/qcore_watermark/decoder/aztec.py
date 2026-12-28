"""Aztec Code 检测与解码（纯 Python 移植实现）。

覆盖 Compact / Full 两种符号、矩阵方向纠正、模式信息环与数据层
（含参考网格跳过）逆向布局、GF(2^m) Reed-Solomon 纠错及 Aztec
高等级文本模式解码。
"""

from __future__ import annotations

import math
import time

from typing import Optional

import numpy as np

from .common import (
    BarcodeResult, DecodeError, DecodeOptions, load_gray, sample_bilinear,
    type_filter_allows,
)
from .rs_generic import gf2_power

# (size, compact) -> (layers, codewords, cw_bits)
AZTEC_CONFIGS = {
    (15, True): (1, 17, 6),
    (19, False): (1, 21, 6),
    (19, True): (2, 40, 6),
    (23, False): (2, 48, 6),
    (23, True): (3, 51, 8),
    (27, False): (3, 60, 8),
    (27, True): (4, 76, 8),
    (31, False): (4, 88, 8),
    (37, False): (5, 120, 8),
    (41, False): (6, 156, 8),
    (45, False): (7, 196, 8),
    (49, False): (8, 240, 8),
    (53, False): (9, 230, 10),
    (57, False): (10, 272, 10),
    (61, False): (11, 316, 10),
    (67, False): (12, 364, 10),
    (71, False): (13, 416, 10),
    (75, False): (14, 470, 10),
    (79, False): (15, 528, 10),
    (83, False): (16, 588, 10),
    (87, False): (17, 652, 10),
    (91, False): (18, 720, 10),
    (95, False): (19, 790, 10),
    (101, False): (20, 864, 10),
    (105, False): (21, 940, 10),
    (109, False): (22, 1020, 10),
    (113, False): (23, 920, 12),
    (117, False): (24, 992, 12),
    (121, False): (25, 1066, 12),
    (125, False): (26, 1144, 12),
    (131, False): (27, 1224, 12),
    (135, False): (28, 1306, 12),
    (139, False): (29, 1392, 12),
    (143, False): (30, 1480, 12),
    (147, False): (31, 1570, 12),
    (151, False): (32, 1664, 12),
}

AZTEC_PRIMITIVES = {4: 19, 6: 67, 8: 301, 10: 1033, 12: 4201}

_FIELDS: dict[int, object] = {}


def _field(bits: int):
    f = _FIELDS.get(bits)
    if f is None:
        f = gf2_power(bits, AZTEC_PRIMITIVES[bits])
        _FIELDS[bits] = f
    return f


def _mode_coords(size: int, compact: bool) -> list[tuple[int, int]]:
    center = size // 2
    ring_radius = 5 if compact else 7
    side_size = 7 if compact else 11
    total_bits = (7 if compact else 10) * 4
    out: list[tuple[int, int]] = []
    index = 0
    while len(out) < total_bits:
        if not compact and index % side_size == 5:
            index += 1
        if index < side_size:
            x = index + 2 - ring_radius
            y = -ring_radius
        elif index < side_size * 2:
            x = ring_radius
            y = index % side_size + 2 - ring_radius
        elif index < side_size * 3:
            x = ring_radius - index % side_size - 2
            y = ring_radius
        elif index < side_size * 4:
            x = -ring_radius
            y = ring_radius - index % side_size - 2
        else:
            break
        out.append((center + y, center + x))
        index += 1
    return out


def _data_coords(size: int, compact: bool, layers_count: int,
                 cw_bits: int, cw_count: int) -> list[tuple[int, int]]:
    """严格复刻编码端数据放置路径，返回 full_bits 顺序对应的格点坐标。"""
    center = size // 2
    ring_radius = 5 if compact else 7
    coords: list[tuple[int, int]] = []
    num = 2
    side = 0  # top, right, bottom, left
    layer_index = 0
    pos_x = center - ring_radius
    pos_y = center - ring_radius - 1
    total_bits = cw_count * cw_bits
    for _ in range(0, total_bits, 2):
        num += 1
        max_num = ring_radius * 2 + layer_index * 4 + (4 if compact else 3)
        if layer_index >= layers_count:
            raise ValueError("layer count exceeded")
        if side == 0:
            dy0 = 1 if not compact and (center - pos_y) % 16 == 0 else 0
            dy1 = 2 if not compact and (center - pos_y + 1) % 16 == 0 else 1
            c0 = (pos_y - dy0, pos_x)
            c1 = (pos_y - dy1, pos_x)
            pos_x += 1
            if num > max_num:
                num = 2
                side = 1
                pos_x -= 1
                pos_y += 1
            if not compact and (center - pos_x) % 16 == 0:
                pos_x += 1
            if not compact and (center - pos_y) % 16 == 0:
                pos_y += 1
            coords.extend((c0, c1))
        elif side == 1:
            dx0 = 1 if not compact and (center - pos_x) % 16 == 0 else 0
            dx1 = 2 if not compact and (center - pos_x + 1) % 16 == 0 else 1
            c0 = (pos_y, pos_x - dx1)  # bits_pair[0]
            c1 = (pos_y, pos_x - dx0)  # bits_pair[1]
            pos_y += 1
            if num > max_num:
                num = 2
                side = 2
                pos_x -= 2
                if not compact and (center - pos_x - 1) % 16 == 0:
                    pos_x -= 1
                pos_y -= 1
            if not compact and (center - pos_y) % 16 == 0:
                pos_y += 1
            if not compact and (center - pos_x) % 16 == 0:
                pos_x -= 1
            coords.extend((c0, c1))
        elif side == 2:
            dy0 = 1 if not compact and (center - pos_y) % 16 == 0 else 0
            dy1 = 2 if not compact and (center - pos_y + 1) % 16 == 0 else 1
            c0 = (pos_y - dy1, pos_x)  # bits_pair[0]
            c1 = (pos_y - dy0, pos_x)  # bits_pair[1]
            pos_x -= 1
            if num > max_num:
                num = 2
                side = 3
                pos_x += 1
                pos_y -= 2
                if not compact and (center - pos_y - 1) % 16 == 0:
                    pos_y -= 1
            if not compact and (center - pos_x) % 16 == 0:
                pos_x -= 1
            if not compact and (center - pos_y) % 16 == 0:
                pos_y -= 1
            coords.extend((c0, c1))
        else:
            dx0 = 1 if not compact and (center - pos_x) % 16 == 0 else 0
            dx1 = 2 if not compact and (center - pos_x - 1) % 16 == 0 else 1
            c0 = (pos_y, pos_x + dx1)  # bits_pair[0]
            c1 = (pos_y, pos_x + dx0)  # bits_pair[1]
            pos_y -= 1
            if num > max_num:
                num = 2
                side = 0
                layer_index += 1
            if not compact and (center - pos_y) % 16 == 0:
                pos_y -= 1
            coords.extend((c0, c1))
    return coords


# ---------------------------------------------------------------------------
# Aztec 高等级模式解码
# ---------------------------------------------------------------------------

_UPPER = {0: "PS", 1: " ", 28: "LL", 29: "ML", 30: "DL", 31: "BS"}
for _i, _ch in enumerate("ABCDEFGHIJKLMNOPQRSTUVWXYZ"):
    _UPPER[2 + _i] = _ch
_LOWER = {0: "PS", 1: " ", 28: "US", 29: "ML", 30: "DL", 31: "BS"}
for _i, _ch in enumerate("abcdefghijklmnopqrstuvwxyz"):
    _LOWER[2 + _i] = _ch
_MIXED = {0: "PS", 1: " ", 28: "PL", 29: "UL", 30: "LL", 31: "BS"}
for _i, _ch in enumerate("\x01\x02\x03\x04\x05\x06\x07\x08\t\n\x0b\x0c\r\x1b\x1c\x1d\x1e\x1f"):
    _MIXED[2 + _i] = _ch
for _i, _ch in enumerate("@\\^_`|~\x7f"):
    _MIXED[20 + _i] = _ch
_PUNCT = {0: "FLG", 1: "\r", 2: "\r\n", 3: ". ", 4: ", ", 5: ": "}
for _i, _ch in enumerate("!\"#$%&'()*+,-./:;<=>?[]{}"):
    _PUNCT[6 + _i] = _ch
_PUNCT[31] = "UL"
_DIGIT = {0: "PS", 1: " ", 12: ",", 13: ".", 14: "UL", 15: "US"}
for _i, _ch in enumerate("0123456789"):
    _DIGIT[2 + _i] = _ch


class _BitReader:
    def __init__(self, bits: list[int]):
        self.bits = bits
        self.pos = 0

    def remaining(self) -> int:
        return len(self.bits) - self.pos

    def read(self, n: int) -> int:
        if n < 0 or self.pos + n > len(self.bits):
            raise ValueError("aztec bitstream exhausted")
        v = 0
        for _ in range(n):
            v = (v << 1) | self.bits[self.pos]
            self.pos += 1
        return v


def _decode_aztec_bits(bits: list[int]) -> str:
    r = _BitReader(bits)
    mode = "U"
    out = bytearray()
    tables = {"U": (_UPPER, 5), "L": (_LOWER, 5), "M": (_MIXED, 5),
              "P": (_PUNCT, 5), "D": (_DIGIT, 4)}
    shift_mode: Optional[str] = None
    eci = 0
    while r.remaining() > 0:
        cur = shift_mode or mode
        if r.remaining() < tables[cur][1]:
            break
        table, nbits = tables[cur]
        code = r.read(nbits)
        val = table.get(code)
        if val is None:
            raise ValueError("bad aztec code")
        if cur == "P" and code == 31:
            mode = "U"
            shift_mode = None
            continue
        if cur == "D" and code == 14:
            mode = "U"
            shift_mode = None
            continue
        if val == "PS":
            shift_mode = "P"
            continue
        if val == "LL":
            mode = "L"; shift_mode = None; continue
        if val == "ML":
            mode = "M"; shift_mode = None; continue
        if val == "DL":
            mode = "D"; shift_mode = None; continue
        if val == "PL":
            mode = "P"; shift_mode = None; continue
        if val == "UL":
            mode = "U"; shift_mode = None; continue
        if val == "US":
            shift_mode = "U"
            continue
        if val == "BS":
            length = r.read(5)
            if length == 0:
                length = r.read(11) + 31
            raw = bytes(r.read(8) for _ in range(length))
            if eci == 26:
                out.extend(raw)
            else:
                try:
                    out.extend(raw.decode("latin-1").encode("utf-8"))
                except Exception:
                    out.extend(raw)
            shift_mode = None
            continue
        if val == "FLG":
            # Aztec FLG(n)：3 位 n；n=0 为 FNC1，n=1..6 后接 n 位 4-bit ECI 十进制数字
            # （数字编码与 DIGIT 模式一致：码值 2..11 对应字符 '0'..'9'）。
            n = r.read(3)
            if n == 7:
                raise ValueError("invalid Aztec FLG(7)")
            if n == 0:
                shift_mode = None
                continue
            digits: list[str] = []
            for _ in range(n):
                code_digit = r.read(4)
                if code_digit < 2 or code_digit > 11:
                    raise ValueError("invalid Aztec ECI digit")
                digits.append(str(code_digit - 2))
            eci = int("".join(digits))
            shift_mode = None
            continue
        if isinstance(val, bytes):
            out.extend(val)
        else:
            out.extend(val.encode("utf-8"))
        if shift_mode is not None:
            shift_mode = None
    if eci == 26 or any(b >= 0x80 for b in out):
        try:
            return out.decode("utf-8")
        except Exception:
            return out.decode("latin-1", errors="replace")
    return out.decode("latin-1")


def _validate_center(grid: list[list[int]], compact: bool) -> float:
    n = len(grid)
    c = n // 2
    radius = 5 if compact else 7
    ok = 0
    total = 0
    for r in range(c - radius, c + radius + 1):
        for col in range(c - radius, c + radius + 1):
            if r < 0 or col < 0 or r >= n or col >= n:
                continue
            d = max(abs(r - c), abs(col - c))
            # 模式信息用 ±radius 外圈，这里只校验内层 0..radius-1
            if d >= radius:
                continue
            expect = 1 if d % 2 == 0 else 0
            ok += 1 if grid[r][col] == expect else 0
            total += 1
    # 中心暗块权重大
    return ok / total if total else 0.0


def _decode_grid(grid: list[list[int]], size: int, compact: bool) -> Optional[str]:
    layers, cw_count, cw_bits = AZTEC_CONFIGS[(size, compact)]
    mcoords = _mode_coords(size, compact)
    c = size // 2
    n_ring = 7 if compact else 10
    data_m = 2 if compact else 4
    mode_cw = 4 if compact else 4
    ec_n = 5 if compact else 6
    mode_bits = [grid[r][col] for r, col in mcoords]
    # 每 4 位一个大端码字
    words = []
    for i in range(0, len(mode_bits), 4):
        v = 0
        for b in mode_bits[i:i + 4]:
            v = (v << 1) | b
        words.append(v)
    if len(words) != n_ring:
        return None
    try:
        field16 = _field(4)
        corrected, _ = field16.decode(words, ec_n, first_root=1)
    except Exception:
        return None
    mbits = []
    for w in corrected[:data_m]:
        for shift in (3, 2, 1, 0):
            mbits.append((w >> shift) & 1)
    if compact:
        layer_val = 0
        for b in mbits[:2]:
            layer_val = (layer_val << 1) | b
        cw_val = 0
        for b in mbits[2:8]:
            cw_val = (cw_val << 1) | b
    else:
        layer_val = 0
        for b in mbits[:5]:
            layer_val = (layer_val << 1) | b
        cw_val = 0
        for b in mbits[5:16]:
            cw_val = (cw_val << 1) | b
    layers_dec = layer_val + 1
    data_cw_count = cw_val + 1
    if layers_dec != layers or data_cw_count <= 0 or data_cw_count > cw_count:
        return None
    coords = _data_coords(size, compact, layers, cw_bits, cw_count)
    full_bits = [grid[r][col] for r, col in coords]
    full_bits = full_bits[::-1]
    cws = []
    for i in range(0, len(full_bits), cw_bits):
        chunk = full_bits[i:i + cw_bits]
        v = 0
        for b in chunk:
            v = (v << 1) | b
        cws.append(v)
    if len(cws) != cw_count:
        return None
    try:
        field = _field(cw_bits)
        corrected_cw, _ = field.decode(cws, cw_count - data_cw_count, first_root=1)
    except Exception:
        return None
    bits: list[int] = []
    for w in corrected_cw[:data_cw_count]:
        word_bits = [(w >> shift) & 1 for shift in range(cw_bits - 1, -1, -1)]
        # 去填充：前 cw_bits-1 位全 0 或全 1 时末位是反填充位，不进入数据流
        if cw_bits > 1 and (all(b == 0 for b in word_bits[:-1]) or all(b == 1 for b in word_bits[:-1])):
            word_bits = word_bits[:-1]
        bits.extend(word_bits)
    try:
        return _decode_aztec_bits(bits)
    except Exception:
        return None


# ---------------------------------------------------------------------------
# 图像采样
# ---------------------------------------------------------------------------

def _rotate_grid(g: list[list[int]], k: int) -> list[list[int]]:
    for _ in range(k % 4):
        g = [list(row) for row in zip(*g[::-1])]
    return g


def _sample_grid(gray: np.ndarray, quad: np.ndarray, size: int) -> Optional[list[list[int]]]:
    from .datamatrix import _sample_homography
    try:
        mat = _sample_homography(gray, quad, size)
        return [[int(v) for v in row] for row in mat]
    except Exception:
        return None


def _binarize_masks(gray: np.ndarray):
    from .datamatrix import _binarize_variants
    return _binarize_variants(gray)


def _mask_quad(mask: np.ndarray, margin: int = 0) -> Optional[np.ndarray]:
    ys, xs = np.nonzero(mask)
    if len(xs) < 30:
        return None
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    if x1 - x0 < 10 or y1 - y0 < 10:
        return None
    return np.array([[x0, y0], [x1, y0], [x1, y1], [x0, y1]], dtype=float)




# ---------------------------------------------------------------------------
# 透视 / 褶皱兜底采样
# ---------------------------------------------------------------------------

def _local_threshold(values: np.ndarray) -> float:
    v = np.clip(np.round(values), 0, 255).astype(np.uint8).ravel()
    if v.size == 0:
        return 128.0
    hist = np.bincount(v, minlength=256).astype(np.float64)
    total = float(v.size)
    sum_all = float(np.dot(np.arange(256), hist))
    wb = sb = 0.0
    best = -1.0
    th = 128.0
    for i in range(256):
        wb += hist[i]
        if wb == 0:
            continue
        wf = total - wb
        if wf == 0:
            break
        sb += i * hist[i]
        mb = sb / wb
        mf = (sum_all - sb) / wf
        var = wb * wf * (mb - mf) ** 2
        if var > best:
            best = var
            th = i + 0.5
    return th


def _bits_from_points(gray: np.ndarray, xs: np.ndarray, ys: np.ndarray, size: int) -> list[list[int]]:
    vals = sample_bilinear(gray, xs, ys)
    th = _local_threshold(vals)
    bits = (vals < th).astype(np.int64).reshape(size, size)
    return bits.tolist()


def _try_grid_decode(grid: list[list[int]], size: int, compact: bool, try_mirrored: bool = True):
    # 中心靶校验在旋转/镜像下不变，只需计算一次
    if _validate_center(grid, compact) < 0.72:
        return None
    for mirrored in ((False, True) if try_mirrored else (False,)):
        base = [row[::-1] for row in grid] if mirrored else grid
        for rot in range(4):
            g = _rotate_grid(base, rot)
            text = _decode_grid(g, size, compact)
            if text:
                return text, mirrored, rot
    return None


def _sample_bilinear_quad(gray: np.ndarray, quad: np.ndarray, size: int) -> list[list[int]]:
    u = (np.arange(size) + 0.5) / size
    v = (np.arange(size) + 0.5) / size
    uu, vv = np.meshgrid(u, v)
    tl, tr, br, bl = quad
    top_x = tl[0] * (1 - uu) + tr[0] * uu
    top_y = tl[1] * (1 - uu) + tr[1] * uu
    bot_x = bl[0] * (1 - uu) + br[0] * uu
    bot_y = bl[1] * (1 - uu) + br[1] * uu
    xs = top_x * (1 - vv) + bot_x * vv
    ys = top_y * (1 - vv) + bot_y * vv
    return _bits_from_points(gray, xs, ys, size)


def _sample_warped_square(gray: np.ndarray, cx: float, cy: float, width: float, size: int,
                          amp_x: float, amp_y: float, period: float,
                          phase_x: float, phase_y: float) -> list[list[int]]:
    u = (np.arange(size) + 0.5) / size
    v = (np.arange(size) + 0.5) / size
    uu, vv = np.meshgrid(u, v)
    xu = cx - width * 0.5 + uu * width
    yu = cy - width * 0.5 + vv * width
    fy = (yu - cy) / max(1.0, period)
    fx = (xu - cx) / max(1.0, period)
    dx = amp_x * np.sin(2.0 * np.pi * fy + phase_x) + 0.35 * amp_x * np.sin(4.0 * np.pi * fy)
    dy = amp_y * np.sin(2.0 * np.pi * fx + phase_y)
    return _bits_from_points(gray, xu - dx, yu - dy, size)


def _simple_center_candidates(gray: np.ndarray, mask: np.ndarray):
    """快速中心靶筛选：只采样符号中心方形靶心，避免无码图片进入兜底搜索。"""
    ys, xs = np.nonzero(mask)
    if xs.size < 50:
        return []
    bx0, bx1 = int(xs.min()), int(xs.max()) + 1
    by0, by1 = int(ys.min()), int(ys.max()) + 1
    bw, bh = bx1 - bx0, by1 - by0
    if min(bw, bh) < 30:
        return []
    if min(bw, bh) / max(bw, bh) < 0.45:
        return []
    # 真实 Aztec 中心靶是二维同心方环，横纵两个方向都必须有明暗交替；
    # 一维竖条码（仅横向交替）或横条码不能仅凭单向纹路进入昂贵的透视/褶皱搜索。
    center_mask = mask[by0:by1, bx0:bx1]
    cy0, cy1 = int(bh * 0.25), max(int(bh * 0.75), int(bh * 0.25) + 1)
    cx0, cx1 = int(bw * 0.25), max(int(bw * 0.75), int(bw * 0.25) + 1)
    central = center_mask[cy0:cy1, cx0:cx1]
    if central.size:
        vary_y = float(np.mean(central[1:] != central[:-1])) if central.shape[0] > 1 else 0.0
        vary_x = float(np.mean(central[:, 1:] != central[:, :-1])) if central.shape[1] > 1 else 0.0
        if min(vary_x, vary_y) < 0.01:
            return []
    bcx, bcy = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
    bmean = (bw + bh) / 2.0
    # 预生成中心靶采样偏移（最大 13x13，对应 full 模式 radius=7）
    off = np.arange(-6, 7)
    dr, dc = np.meshgrid(off, off, indexing="ij")
    dr = dr.ravel().astype(np.float64)
    dc = dc.ravel().astype(np.float64)
    dmax = np.maximum(np.abs(dr), np.abs(dc)).astype(int)
    exp_full = (dmax % 2 == 0)
    inner = dmax < 5
    exp_compact = exp_full[inner]
    scored = []
    for (size, compact), _cfg in AZTEC_CONFIGS.items():
        if size > 39:
            continue
        best = 0.0
        for cx in (bcx - 2.0, bcx, bcx + 2.0):
            for cy in (bcy - 2.0, bcy, bcy + 2.0):
                for ratio in (0.9, 1.0):
                    w = bmean * ratio
                    mod = w / size
                    xsv = cx + dc * mod
                    ysv = cy + dr * mod
                    vals = sample_bilinear(gray, xsv, ysv)
                    th = _local_threshold(vals)
                    bits = vals < th
                    if compact:
                        scv = float(np.mean(bits[inner] == exp_compact))
                    else:
                        scv = float(np.mean(bits == exp_full))
                    if scv > best:
                        best = scv
                        if best >= 0.98:
                            break
                if best >= 0.98:
                    break
            if best >= 0.98:
                break
        scored.append((best, size, compact))
    scored.sort(reverse=True)
    return scored


def _decode_aztec_perspective(gray: np.ndarray, box, configs, try_mirrored: bool = True, deadline=None):
    """梯形透视兜底：对候选四边形做双线性网格采样，搜索上下宽度比/平移/高度。"""
    ys, xs = np.nonzero(box)
    if xs.size < 50:
        return None
    bx0, bx1 = int(xs.min()), int(xs.max()) + 1
    by0, by1 = int(ys.min()), int(ys.max()) + 1
    bw, bh = bx1 - bx0, by1 - by0
    if min(bw, bh) < 25:
        return None
    aspect = min(bw, bh) / max(bw, bh)
    if aspect < 0.45:
        return None
    cx = (bx0 + bx1) / 2.0
    tried = [(sc_, sz_, cp_) for sc_, sz_, cp_ in configs[:4] if sc_ >= 0.70]
    if not tried:
        return None
    # 先按参数组合遍历，再依次尝试候选尺寸，命中即返回，避免无效尺寸做全量搜索
    for top_ratio in (0.7, 0.6, 0.8, 0.65, 0.75, 0.85, 0.9, 0.95, 1.0):
        if deadline is not None and time.monotonic() > deadline:
            return None
        for expand in (2, 0, -2, 4, 6):
            bottom_w = bw + 2.0 * expand
            top_w = bottom_w * top_ratio
            if bottom_w < 20 or top_w < 12:
                continue
            for shift in (4, 0, -4, 2, -2):
                for dy0 in (-1, 0, -2, 1):
                    y0 = by0 + dy0
                    for dy1 in (1, 0, 2, -1):
                        y1 = by1 + dy1
                        quad = np.array([
                            [cx + shift - top_w / 2, y0],
                            [cx + shift + top_w / 2, y0],
                            [cx + bottom_w / 2, y1],
                            [cx - bottom_w / 2, y1],
                        ], dtype=float)
                        for (_sc, size, compact) in tried:
                            grid = _sample_bilinear_quad(gray, quad, size)
                            res = _try_grid_decode(grid, size, compact, try_mirrored=try_mirrored)
                            if res:
                                return res, quad
    return None


def _decode_aztec_wrinkle(gray: np.ndarray, box, configs, try_mirrored: bool = True, deadline=None):
    """褶皱兜底：在正方形网格上叠加正弦位移场，搜索振幅/周期/相位。"""
    ys, xs = np.nonzero(box)
    if xs.size < 50:
        return None
    bx0, bx1 = int(xs.min()), int(xs.max()) + 1
    by0, by1 = int(ys.min()), int(ys.max()) + 1
    bw, bh = bx1 - bx0, by1 - by0
    if min(bw, bh) < 30:
        return None
    bcx, bcy = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
    bmean = (bw + bh) / 2.0
    tried = [(sc_, sz_, cp_) for sc_, sz_, cp_ in configs[:4] if sc_ >= 0.72]
    if not tried:
        return None
    n_phases = 8
    for dcx in (-2.0, 0.0, 2.0, -4.0, 4.0):
        for dcy in (-2.0, 0.0, 2.0, -4.0, 4.0):
            if deadline is not None and time.monotonic() > deadline:
                return None
            for ratio in (0.94, 0.9, 0.98, 0.86, 1.0):
                width = bmean * ratio
                period = 1.84 * width
                for amp_r in (0.7, 0.35, 1.0):
                    for amp_y_r in (0.7, 0.35, 1.0):
                        for ip1 in range(n_phases):
                            if deadline is not None and time.monotonic() > deadline:
                                return None
                            p1 = ip1 * math.pi / 4.0
                            for ip2 in range(0, n_phases, 2):
                                p2 = ip2 * math.pi / 4.0
                                for (_sc, size, compact) in tried:
                                    module = width / size
                                    grid = _sample_warped_square(
                                        gray, bcx + dcx, bcy + dcy, width, size,
                                        module * amp_r, module * amp_y_r, period, p1, p2)
                                    res = _try_grid_decode(grid, size, compact, try_mirrored=try_mirrored)
                                    if res:
                                        return res
    return None


def _candidate_quads(mask: np.ndarray) -> list[np.ndarray]:
    """提取候选方形区域：全图暗区包围盒 + 按列投影间隙切分的独立符号区域。"""
    quads: list[np.ndarray] = []
    whole = _mask_quad(mask)
    if whole is not None:
        quads.append(whole)
    h, w = mask.shape
    col_any = mask.any(axis=0)
    if not col_any.any():
        return quads
    gap_min = max(8, int(w * 0.025))
    xs = np.flatnonzero(col_any)
    splits = np.flatnonzero(np.diff(xs) > gap_min)
    starts = [int(xs[0])] + [int(xs[s + 1]) for s in splits]
    ends = [int(xs[s]) for s in splits] + [int(xs[-1])]
    for sx, ex in zip(starts, ends):
        sub = mask[:, sx:ex + 1]
        ys2 = np.flatnonzero(sub.any(axis=1))
        if ys2.size == 0:
            continue
        y0, y1 = int(ys2.min()), int(ys2.max()) + 1
        x0, x1 = sx, ex + 1
        if x1 - x0 < 10 or y1 - y0 < 10:
            continue
        quad = np.array([[x0, y0], [x1, y0], [x1, y1], [x0, y1]], dtype=float)
        if not any(np.allclose(quad, q) for q in quads):
            quads.append(quad)
    return quads


def decode_aztec(gray_or_image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    opts = options or DecodeOptions()
    if not type_filter_allows(opts.enabled_types, "aztec"):
        return []
    gray = load_gray(gray_or_image)
    if gray.size == 0:
        return []
    deadline = None
    if opts.time_budget_ms and opts.time_budget_ms > 0:
        deadline = time.monotonic() + opts.time_budget_ms / 1000.0
    results: list[BarcodeResult] = []
    seen: set[str] = set()
    masks = list(_binarize_masks(gray))
    # 先做一次廉价的中心靶预筛：没有二维同心方环特征的区域（普通图片、QR、
    # 一维条码竖条等）不再枚举全部 Aztec 尺寸与旋转，避免非 Aztec 图片白耗数秒。
    prepared: list[tuple[int, np.ndarray, np.ndarray, np.ndarray, list]] = []
    for mask_index, mask in enumerate(masks[:4]):
        for quad in _candidate_quads(mask):
            x0, y0 = int(quad[0][0]), int(quad[0][1])
            x1, y1 = int(quad[2][0]), int(quad[2][1])
            x0, y0 = max(0, x0), max(0, y0)
            x1, y1 = min(mask.shape[1], x1), min(mask.shape[0], y1)
            w, h = x1 - x0, y1 - y0
            if w <= 0 or h <= 0:
                continue
            # 候选尺寸需与方形符号比例接近
            aspect = min(w, h) / max(w, h)
            if aspect < 0.35:
                continue
            padded = np.pad(mask[y0:y1, x0:x1],
                            ((y0, mask.shape[0] - y1), (x0, mask.shape[1] - x1)))
            scored = _simple_center_candidates(gray, padded)
            if not scored or scored[0][0] < 0.62:
                continue
            prepared.append((mask_index, mask, quad, padded, scored))

    for _mask_index, _mask, quad, _padded, _scored in prepared:
        if deadline is not None and time.monotonic() > deadline:
            break
        x0, y0 = quad[0]
        x1, y1 = quad[2]
        for (size, compact), _cfg in AZTEC_CONFIGS.items():
            if size > 151:
                continue
            if deadline is not None and time.monotonic() > deadline:
                break
            grid = _sample_grid(gray, quad, size)
            if grid is None:
                continue
            for mirrored in ((False, True) if opts.try_mirrored else (False,)):
                base = [row[::-1] for row in grid] if mirrored else grid
                for rot in range(4):
                    g = _rotate_grid(base, rot)
                    if _validate_center(g, compact) < 0.72:
                        continue
                    text = _decode_grid(g, size, compact)
                    if text:
                        if text not in seen:
                            seen.add(text)
                            results.append(BarcodeResult(
                                text=text, symbology="AZTEC",
                                points=tuple((float(px), float(py)) for px, py in
                                             [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]),
                                orientation=rot * 90, is_mirrored=mirrored))
                        return results
    # 兜底：非常规透视梯形 / 褶皱正弦位移场景（仅当简单方形网格能命中 Aztec 中心靶时启动）
    for mask_index, mask, quad, padded, scored in prepared:
        if mask_index >= 2:
            continue
        x0, y0 = quad[0]
        x1, y1 = quad[2]
        x0, y0 = int(x0), int(y0)
        x1, y1 = int(x1), int(y1)
        if x1 - x0 < 30 or y1 - y0 < 30:
            continue
        if not scored or scored[0][0] < 0.70:
            continue
        # 透视梯形搜索
        pres = _decode_aztec_perspective(gray, padded, scored, try_mirrored=opts.try_mirrored, deadline=deadline)
        if pres:
            (text, mirrored, rot), q = pres
            results.append(BarcodeResult(
                text=text, symbology="AZTEC",
                points=tuple((float(px), float(py)) for px, py in q),
                orientation=rot * 90, is_mirrored=mirrored))
            return results
        # 褶皱位移搜索
        wres = _decode_aztec_wrinkle(gray, padded, scored, try_mirrored=opts.try_mirrored, deadline=deadline)
        if wres:
            text, mirrored, rot = wres
            xm = (x0 + x1) / 2.0
            ym = (y0 + y1) / 2.0
            d = min(x1 - x0, y1 - y0) / 2.0
            results.append(BarcodeResult(
                text=text, symbology="AZTEC",
                points=((xm - d, ym - d), (xm + d, ym - d), (xm + d, ym + d), (xm - d, ym + d)),
                orientation=rot * 90, is_mirrored=mirrored))
            return results
    return results


__all__ = ["decode_aztec", "AZTEC_CONFIGS"]
