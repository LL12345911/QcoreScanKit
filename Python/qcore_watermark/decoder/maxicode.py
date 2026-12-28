"""MaxiCode 检测与解码（纯 Python 实现，对齐 iOS QCMaxiCode）。

- 30×33 六边形模块网格采样（支持 0°/180°、正反色、90°/270° 旋转）；
- GF(64) Reed-Solomon 主消息/次级消息纠错；
- Code Set A/B/C/D/E、移位、扩展字符集与数字压缩解码；
- Mode 2/3 邮编、国家代码、服务类别字段解析，Mode 4/5 消息解码。
"""

from __future__ import annotations

import math
from typing import Optional

import numpy as np
from PIL import Image

from ..maxicode_tables import (
    MAXICODE_CODEWORDS,
    MAXICODE_GRID,
    MAXICODE_HEIGHT,
    MAXICODE_ORIENTATION_DARK,
    MAXICODE_WIDTH,
)
from .common import BarcodeResult, DecodeOptions, load_gray, type_filter_allows
from .rs_generic import gf64_0x43

_ROW_STEP_RATIO = 0.86602540378443864676
_HEX_HEIGHT_RATIO = 1.15470053837925152902
_BOUNDING_WIDTH_MODULES = 30.0
_SYMBOL_HEIGHT_MODULES = 28.867513459481287477

_GRID = np.asarray(MAXICODE_GRID, dtype=np.int32)
_ORIENT = np.zeros((MAXICODE_HEIGHT, MAXICODE_WIDTH), dtype=bool)
for _x, _y in MAXICODE_ORIENTATION_DARK:
    _ORIENT[_y, _x] = True

# 预计算结构参考矩阵（1=暗）
_STRUCT = np.zeros((MAXICODE_HEIGHT, MAXICODE_WIDTH), dtype=bool)
for _y in range(MAXICODE_HEIGHT):
    for _x in range(MAXICODE_WIDTH):
        if _GRID[_y, _x] != 0:
            continue
        _cx = (_x + 34.5 / 35.0) if (_y & 1) else (_x + 16.5 / 35.0)
        _cy = _y + 20.0 / 30.0
        _dx = (_cx - 507.0 / 35.0) * 35.0
        _dy = (_cy - 506.0 / 30.0) * 30.0
        _d = math.hypot(_dx, _dy)
        _STRUCT[_y, _x] = (20.0 <= _d < 46.0) or (73.0 <= _d < 100.0) or (126.0 <= _d < 153.0)
_STRUCT[_ORIENT] = True
_FIXED_MASK = (_GRID == 0)


def _structure_matches(mat: np.ndarray) -> bool:
    fixed = mat[_FIXED_MASK]
    if not np.array_equal(fixed, _STRUCT[_FIXED_MASK]):
        return False
    return bool(mat[0, 28] and mat[0, 29])


def _rotate180(mat: np.ndarray) -> np.ndarray:
    return mat[::-1, ::-1]


# ---------------------------------------------------------------------------
# RS 与文本
# ---------------------------------------------------------------------------

def _rs_decode(received: np.ndarray, ec_len: int) -> Optional[tuple[np.ndarray, int]]:
    try:
        corrected, changed = gf64_0x43().decode(list(map(int, received)), ec_len, first_root=1)
    except Exception:
        return None
    return np.asarray(corrected, dtype=int), changed


_GSET_A = {
    **{v: v + 64 for v in range(1, 27)},
    28: 28, 29: 29, 30: 30, 32: 32,
    **{v: v for v in range(34, 59)},
}
_GSET_B = {0: 96, **{v: v + 96 for v in range(1, 27)}, 32: 123, 34: 125, 35: 126, 36: 127,
           37: 59, 38: 60, 39: 61, 40: 62, 41: 63, 42: 91, 43: 92, 44: 93, 45: 94, 46: 95,
           47: 32, 48: 44, 49: 46, 50: 47, 51: 58, 52: 64, 53: 33, 54: 124}
_GSET_C = {**{v: v + 192 for v in range(27)}, **{v: v + 187 for v in range(32, 37)},
           **{v: v + 80 for v in range(48, 58)}, 37: 170, 38: 172, 39: 177, 40: 178, 41: 179,
           42: 181, 43: 185, 44: 186, 45: 188, 46: 189, 47: 190}
_GSET_D = {**{v: v + 224 for v in range(27)}, **{v: v + 219 for v in range(32, 37)},
           **{v: v + 91 for v in range(47, 58)}, 37: 161, 38: 168, 39: 171, 40: 175, 41: 176,
           42: 180, 43: 183, 44: 184, 45: 187, 46: 191}
_GSET_E = {**{v: v for v in range(27)}, 30: 27, 32: 28, 33: 29, 34: 30, 35: 31, 36: 159,
           37: 160, **{v: v + 124 for v in range(38, 44)}, 44: 169, 45: 173, 46: 174,
           47: 182, **{v: v + 101 for v in range(48, 58)}, 59: 32}


def _decode_text_words(words: list[int]) -> str:
    chars: list[str] = []
    cur = 0
    i = 0
    n = len(words)
    while i < n:
        value = words[i]
        i += 1
        if value < 0 or value > 63:
            raise ValueError("MaxiCode 码字超出范围")
        if value == 33:
            if any(w != 33 for w in words[i:]):
                raise ValueError("MaxiCode 填充码字后仍有数据")
            break
        if value == 63:
            cur ^= 1
            continue
        if value == 59:
            if i >= n:
                raise ValueError("MaxiCode 移位序列不完整")
            shifted = words[i]
            i += 1
            cp = _GSET_B.get(shifted) if cur == 0 else _GSET_A.get(shifted)
            if cp is None:
                raise ValueError("MaxiCode 移位目标无效")
            chars.append(chr(cp))
            continue
        if 60 <= value <= 62:
            if i >= n:
                raise ValueError("MaxiCode 扩展字符序列不完整")
            shifted = words[i]
            i += 1
            table = _GSET_C if value == 60 else _GSET_D if value == 61 else _GSET_E
            cp = table.get(shifted)
            if cp is None:
                raise ValueError("MaxiCode 扩展字符无效")
            chars.append(chr(cp))
            continue
        if value == 31:
            if i + 5 > n:
                raise ValueError("MaxiCode 数字压缩序列不完整")
            compact = 0
            for _ in range(5):
                compact = compact * 64 + words[i]
                i += 1
            if compact > 999999999:
                raise ValueError("MaxiCode 数字压缩值超过 9 位")
            chars.append(f"{compact:09d}")
            continue
        if value == 27:
            raise ValueError("MaxiCode 暂不支持 ECI 序列")
        cp = _GSET_A.get(value) if cur == 0 else _GSET_B.get(value)
        if cp is None:
            raise ValueError("MaxiCode 码字未分配")
        chars.append(chr(cp))
    return "".join(chars)


def _decode_primary(primary: np.ndarray, mode: int):
    p = [int(v) for v in primary]
    country = ((p[6] >> 4) & 0x03) | (p[7] << 2) | ((p[8] & 0x03) << 8)
    service = ((p[8] >> 2) & 0x0F) | (p[9] << 4)
    if mode == 2:
        length = ((p[5] >> 4) & 0x03) | ((p[6] & 0x0F) << 2)
        postal = ((p[0] >> 4) & 0x03) | (p[1] << 2) | (p[2] << 8) | (p[3] << 14) | (p[4] << 20) | ((p[5] & 0x0F) << 26)
        postal_str = str(postal).zfill(length) if 0 < length <= 10 else str(postal)
    else:
        vals = [0] * 6
        vals[0] = ((p[5] >> 4) & 0x03) | ((p[6] & 0x0F) << 2)
        vals[1] = ((p[4] >> 4) & 0x03) | ((p[5] & 0x0F) << 2)
        vals[2] = ((p[3] >> 4) & 0x03) | ((p[4] & 0x0F) << 2)
        vals[3] = ((p[2] >> 4) & 0x03) | ((p[3] & 0x0F) << 2)
        vals[4] = ((p[1] >> 4) & 0x03) | ((p[2] & 0x0F) << 2)
        vals[5] = ((p[0] >> 4) & 0x03) | ((p[1] & 0x0F) << 2)
        chars = []
        for v in vals:
            cp = _GSET_A.get(v)
            if cp is None:
                raise ValueError("Mode 3 邮编无效")
            chars.append(chr(cp))
        postal_str = "".join(chars).strip()
    return postal_str, country, service


# ---------------------------------------------------------------------------
# 模块矩阵解码
# ---------------------------------------------------------------------------

def decode_maxicode_matrix(matrix) -> Optional[BarcodeResult]:
    mat0 = np.asarray(matrix, dtype=bool)
    if mat0.shape != (MAXICODE_HEIGHT, MAXICODE_WIDTH):
        return None
    for rot_idx, oriented in enumerate((mat0, _rotate180(mat0))):
        for inverted in (False, True):
            mat = (~oriented) if inverted else oriented
            if not _structure_matches(mat):
                continue
            codewords = [0] * MAXICODE_CODEWORDS
            for y in range(MAXICODE_HEIGHT):
                for x in range(MAXICODE_WIDTH):
                    seq = int(_GRID[y, x])
                    if seq <= 0:
                        continue
                    wire = seq + 5
                    cw = wire // 6 - 1
                    bit = 5 - (wire % 6)
                    if mat[y, x] and 0 <= cw < MAXICODE_CODEWORDS:
                        codewords[cw] |= 1 << bit
            prim = _rs_decode(np.asarray(codewords[:20]), 10)
            if prim is None:
                continue
            primary, pc = prim
            mode = int(primary[0]) & 0x0F
            if mode < 2 or mode > 5:
                continue
            sec_len = 68 if mode == 5 else 84
            ec_len = 56 if mode == 5 else 40
            half_data = sec_len // 2
            half_ec = ec_len // 2
            even = np.asarray([codewords[20 + 2 * i] for i in range(half_data)] +
                              [codewords[20 + sec_len + 2 * i] for i in range(half_ec)])
            odd = np.asarray([codewords[20 + 2 * i + 1] for i in range(half_data)] +
                             [codewords[20 + sec_len + 2 * i + 1] for i in range(half_ec)])
            ev = _rs_decode(even, half_ec)
            od = _rs_decode(odd, half_ec)
            if ev is None or od is None:
                continue
            even_c, ec1 = ev
            odd_c, ec2 = od
            sec_data = []
            for i in range(sec_len):
                sec_data.append(int(even_c[i // 2]) if i % 2 == 0 else int(odd_c[(i - 1) // 2]))
            message: list[int] = []
            if mode in (4, 5):
                prefix = [int(primary[1 + i]) for i in range(9)]
                plen = 9
                while plen > 0 and prefix[plen - 1] == 33:
                    plen -= 1
                message.extend(prefix[:plen])
            message.extend(sec_data)
            try:
                text = _decode_text_words(message)
            except Exception:
                continue
            postal = ""
            country = 0
            service = 0
            if mode in (2, 3):
                try:
                    postal, country, service = _decode_primary(primary, mode)
                except Exception:
                    continue
            extra = {"mode": mode, "postal_code": postal, "country_code": country,
                     "service_class": service, "corrections": pc + ec1 + ec2,
                     "orientation": 180.0 if rot_idx else 0.0}
            return BarcodeResult(text=text, symbology="MaxiCode", orientation=180.0 if rot_idx else 0.0,
                                 corrections=pc + ec1 + ec2, extra=extra)
    return None


# ---------------------------------------------------------------------------
# 图像采样
# ---------------------------------------------------------------------------

def _sample_matrix(binary: np.ndarray, left: float, top: float, mw: float,
                   inverted180: bool) -> np.ndarray:
    h, w = binary.shape
    row_step = mw * _ROW_STEP_RATIO
    hex_h = mw * _HEX_HEIGHT_RATIO
    off = mw * 0.18
    offsets = [(0.0, 0.0), (-off, 0.0), (off, 0.0), (0.0, -off), (0.0, off)]
    out = np.zeros((MAXICODE_HEIGHT, MAXICODE_WIDTH), dtype=bool)
    for y in range(MAXICODE_HEIGHT):
        row_shift = (0.0 if inverted180 else 0.5) if (y & 1) else (0.5 if inverted180 else 0.0)
        cy = top + hex_h * 0.5 + y * row_step
        for x in range(MAXICODE_WIDTH):
            cx = left + (0.5 + x + row_shift) * mw
            votes = 0
            for ox, oy in offsets:
                px = int(math.floor(cx + ox))
                py = int(math.floor(cy + oy))
                if 0 <= px < w and 0 <= py < h and binary[py, px]:
                    votes += 1
            out[y, x] = votes >= 3
    return out


def _decode_binary_exact(binary: np.ndarray) -> Optional[BarcodeResult]:
    ys, xs = np.nonzero(binary)
    if xs.size == 0:
        return None
    min_x, max_x = int(xs.min()), int(xs.max())
    min_y, max_y = int(ys.min()), int(ys.max())
    box_w = max_x - min_x + 1
    box_h = max_y - min_y + 1
    if box_w < 24 or box_h < 24:
        return None
    low = max(box_w / 30.4, box_h / 29.2)
    high = min(box_w / 29.6, box_h / 28.5)
    if low > high:
        mid = (low + high) * 0.5
        low, high = mid * 0.94, mid * 1.06
    for step in range(18):
        mw = low + (high - low) * step / 17.0
        sym_w = _BOUNDING_WIDTH_MODULES * mw
        sym_h = _SYMBOL_HEIGHT_MODULES * mw
        for off_idx in range(2):
            right = (max_x + 1) + (0.0 if off_idx == 0 else 0.5 * mw)
            left = right - sym_w
            top = float(min_y)
            mat = _sample_matrix(binary, left, top, mw, False)
            if _structure_matches(mat) or _structure_matches(_rotate180(mat)):
                res = decode_maxicode_matrix(mat)
                if res:
                    return res
        for off_idx in range(2):
            left = min_x - (0.0 if off_idx == 0 else 0.5 * mw)
            bottom = float(max_y + 1)
            top = bottom - sym_h
            mat = _sample_matrix(binary, left, top, mw, True)
            if _structure_matches(mat) or _structure_matches(_rotate180(mat)):
                res = decode_maxicode_matrix(mat)
                if res:
                    return res
    return None


def _decode_binary_crop_rotations(crop: np.ndarray, allow_small_angles: bool = False) -> Optional[BarcodeResult]:
    res = _decode_binary_exact(crop)
    if res:
        return res
    for k in (1, -1):
        rot = np.rot90(crop, k)
        res = _decode_binary_exact(rot)
        if res:
            return res
    if not allow_small_angles:
        return None
    h, w = crop.shape
    im = Image.fromarray((crop.astype(np.uint8) * 255), mode="L")
    for ang in (-15, -12, -9, -6, -3, 3, 6, 9, 12, 15):
        r = np.asarray(im.rotate(ang, resample=Image.NEAREST, expand=True, fillcolor=0)) > 127
        res = _decode_binary_exact(r)
        if res:
            return res
    return None


def _otsu(gray: np.ndarray) -> np.ndarray:
    hist = np.bincount(gray.ravel(), minlength=256).astype(np.float64)
    total = gray.size
    sum_all = np.dot(np.arange(256), hist)
    wb = 0.0
    sb = 0.0
    best = -1.0
    threshold = 128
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
            threshold = i + 1
    return gray < threshold


def decode_maxicode(gray_or_image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    opts = options or DecodeOptions()
    if not type_filter_allows(opts.enabled_types, "maxicode"):
        return []
    gray = load_gray(gray_or_image)
    if gray.size == 0:
        return []
    masks = [_otsu(gray)]
    # 尝试反色掩码（allow_inverted=False 时仅扫描正向）
    for inv in ((False, True) if opts.allow_inverted else (False,)):
        mask = masks[0] if not inv else ~masks[0]
        if mask.sum() < 100:
            continue
        res = _decode_binary_exact(mask)
        if res:
            return [res]
        res = _decode_binary_crop_rotations(mask, allow_small_angles=False)
        if res:
            return [res]
    return []


__all__ = ["decode_maxicode", "decode_maxicode_matrix"]
