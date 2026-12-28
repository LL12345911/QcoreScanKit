"""一维码解码器与扫描器（EAN-13/UPC-A、Code128、Code39、ITF、Codabar）。

算法按 iOS `QC1DCode128.h` / `QC1DEAN.h` / `QC1DCode39.h` / `QC1DITF.h` /
`QC1DCodabar.h` 的条空宽度匹配规则移植，扫描层在 Python 侧用多角度、
多扫描线、逐行 Otsu 与局部均值去光照实现。
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable, Optional

import numpy as np
from PIL import Image

from .common import BarcodeResult, DecodeOptions, load_gray

# ---------------------------------------------------------------------------
# Code 128
# ---------------------------------------------------------------------------


# 107 个 Code128 符号模板（含 stop 106），与 iOS QC1DCode128Patterns 一致。
C128_PATTERNS = [
    "212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213",
    "221312", "231212", "112232", "122132", "122231", "113222", "123122", "123221", "223211", "221132",
    "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212", "322112", "322211",
    "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313",
    "231113", "231311", "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331",
    "231131", "213113", "213311", "213131", "311123", "311321", "331121", "312113", "312311", "332111",
    "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
    "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111",
    "111242", "121142", "121241", "114212", "124112", "124211", "411212", "421112", "421211", "212141",
    "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113", "411311", "113141",
    "114131", "311141", "411131", "211412", "211214", "211232", "2331112",
]
C128_TEMPLATE = [tuple(ord(ch) - 48 for ch in p) for p in C128_PATTERNS]
C128_TOTAL = [sum(t) for t in C128_TEMPLATE]


def _c128_prepare(tmpl: tuple[int, ...]):
    """预计算模板常量，避免每次匹配重复求平方和与条空符号和。"""
    n = len(tmpl)
    a11 = 0.0
    a12 = 0.0
    signs = []
    for i, p in enumerate(tmpl):
        sign = 1.0 if (i & 1) == 0 else -1.0
        signs.append(sign)
        a11 += p * p
        a12 += p * sign
    return tmpl, len(tmpl), sum(tmpl), a11, a12, tuple(signs)


C128_INFO = [_c128_prepare(t) for t in C128_TEMPLATE]
_C128_MAX_ERR = 0.62


def _c128_pattern_error(runs, start: int, info, max_err: float = _C128_MAX_ERR) -> float:
    tmpl, n, total, a11, a12, signs = info
    s = 0.0
    b1 = 0.0
    b2 = 0.0
    for i in range(n):
        r = runs[start + i]
        if r <= 0:
            return 1e9
        p = tmpl[i]
        s += r
        b1 += r * p
        b2 += r * signs[i]
    if s <= 0:
        return 1e9
    scale = s / total
    # 最小二乘拟合条空展宽偏置（低分辨率/模糊场景）
    sc = 0.0
    bias = 0.0
    det = a11 * n - a12 * a12
    if det > 1e-6:
        sc = (b1 * n - b2 * a12) / det
        bias = (a11 * b2 - a12 * b1) / det
        if sc > 0:
            lim = sc * 0.85
            if bias > lim:
                bias = lim
            elif bias < -lim:
                bias = -lim
        else:
            sc = 0.0
    err = 0.0
    be = 0.0
    norm_cut = max_err * n * scale
    # 同时累计普通归一化误差与带展宽偏置的拟合误差，二者均超过阈值时立即放弃，
    # 对噪声/二维码纹理海量错误模板显著减少无效计算。
    for i in range(n):
        r = runs[start + i]
        p = tmpl[i]
        diff = r - scale * p
        err += -diff if diff < 0 else diff
        if sc > 0:
            d = r - (sc * p + bias * signs[i])
            be += -d if d < 0 else d
            if err > norm_cut and be > max_err * n * sc:
                return 1e9
        elif err > norm_cut:
            return 1e9
    norm = err / n / scale
    if sc > 0:
        bnorm = be / n / sc
        if bnorm < norm:
            norm = bnorm
    return norm


def _c128_match_symbol(runs, start: int, lo: int = 0, hi: int = 102):
    best_v = -1
    best_e = 1e9
    for v in range(lo, hi + 1):
        e = _c128_pattern_error(runs, start, C128_INFO[v])
        if e < best_e:
            best_e = e
            best_v = v
            if e < 0.12:
                break
    if best_v < 0 or best_e > _C128_MAX_ERR:
        return None
    return best_v, best_e


def _c128_verify_checksum(symbols: list[int]) -> bool:
    if len(symbols) < 2:
        return False
    calc = symbols[0] % 103
    for i in range(1, len(symbols) - 1):
        calc = (calc + symbols[i] * i) % 103
    return calc == symbols[-1]


def _c128_decode_symbols(symbols: list[int]) -> Optional[str]:
    start = symbols[0]
    if start < 103 or start > 105 or len(symbols) < 2:
        return None
    out: list[int] = []
    code_set = start - 103
    shift = -1
    for value in symbols[1:-1]:
        active = shift if shift >= 0 else code_set
        shift = -1
        if active == 2:
            if value <= 99:
                out.append(48 + value // 10)
                out.append(48 + value % 10)
            elif value == 100:
                code_set = 1
            elif value == 101:
                code_set = 0
            elif value == 102:
                if out:
                    out.append(0x1D)
            else:
                return None
            continue
        if active == 0:
            if value <= 63:
                out.append(32 + value)
            elif value <= 95:
                out.append(value - 64)
            elif value == 98:
                shift = 1
            elif value == 99:
                code_set = 2
            elif value == 100:
                code_set = 1
            elif value == 101:
                pass
            elif value == 102:
                if out:
                    out.append(0x1D)
            else:
                return None
            continue
        if value <= 95:
            out.append(32 + value)
        elif value == 98:
            shift = 0
        elif value == 99:
            code_set = 2
        elif value == 100:
            pass
        elif value == 101:
            code_set = 0
        elif value == 102:
            if out:
                out.append(0x1D)
        else:
            return None
    if not out:
        return None
    try:
        return bytes(out).decode("latin-1")
    except Exception:
        return None


def decode_code128_runs(runs, start: int, run_count: int):
    if run_count < 13:
        return None
    st = _c128_match_symbol(runs, start, 103, 105)
    if st is None:
        return None
    start_value = st[0]
    # 起始符后必须有足够静区（允许行首直接为条码）
    if start > 0 and runs[start - 1] < max(1.0, runs[start] * 0.8):
        return None
    symbols = [start_value]
    pos = 6
    found_stop = False
    while pos < run_count and len(symbols) < 255:
        if pos + 7 <= run_count and _c128_pattern_error(runs, start + pos, C128_INFO[106]) <= _C128_MAX_ERR \
                and _c128_verify_checksum(symbols):
            pos += 7
            found_stop = True
            break
        if pos + 6 > run_count:
            break
        sym = _c128_match_symbol(runs, start + pos, 0, 102)
        if sym is None:
            break
        symbols.append(sym[0])
        pos += 6
    if not found_stop or len(symbols) < 2 or not _c128_verify_checksum(symbols):
        return None
    # stop 后白色静区：静区不足时通常是另一符号内部的反向误匹配
    if pos < run_count:
        stop_scale = sum(runs[start + pos - 7:start + pos]) / 14.0
        if stop_scale > 0 and runs[start + pos] < stop_scale * 4.0:
            return None
    text = _c128_decode_symbols(symbols)
    if text is None:
        return None
    return text, pos, {"module": sum(runs[start + pos - 7:start + pos]) / 14.0}


# ---------------------------------------------------------------------------
# EAN-13 / UPC-A 与 EAN-2 / EAN-5 附加码
# ---------------------------------------------------------------------------

EAN_L = (
    (3, 2, 1, 1), (2, 2, 2, 1), (2, 1, 2, 2), (1, 4, 1, 1), (1, 1, 3, 2),
    (1, 2, 3, 1), (1, 1, 1, 4), (1, 3, 1, 2), (1, 2, 1, 3), (3, 1, 1, 2),
)
EAN_G = (
    (1, 1, 2, 3), (1, 2, 2, 2), (2, 2, 1, 2), (1, 1, 4, 1), (2, 3, 1, 1),
    (1, 3, 2, 1), (4, 1, 1, 1), (2, 1, 3, 1), (3, 1, 2, 1), (2, 1, 1, 3),
)
EAN13_PARITY = (
    "LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
    "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL",
)
EAN5_PARITY = (
    "GGLLL", "GLGLL", "GLLGL", "GLLLG", "LGGLL",
    "LLGGL", "LLLGG", "LGLGL", "LGLLG", "LLGLG",
)


def _ean_width_error(w, exp) -> float:
    total = sum(w)
    if total <= 0:
        return 1e9
    scale = total / 7.0
    err = 0.0
    for i in range(4):
        d = w[i] / scale - exp[i]
        err += -d if d < 0 else d
    return err / 4.0


def _ean_match_left(w):
    best = (1e9, None, False)
    for d in range(10):
        e = _ean_width_error(w, EAN_L[d])
        if e < best[0]:
            best = (e, d, False)
        e = _ean_width_error(w, EAN_G[d])
        if e < best[0]:
            best = (e, d, True)
    if best[1] is None or best[0] > 0.62:
        return None
    return best[1], best[2]


def _ean_match_right(w):
    best_e = 1e9
    best_d = -1
    for d in range(10):
        e = _ean_width_error(w, EAN_L[d])
        if e < best_e:
            best_e = e
            best_d = d
    if best_d < 0 or best_e > 0.62:
        return None
    return best_d


def _ean_check_guard(runs, start: int, count: int, modules: int) -> bool:
    total = 0.0
    for i in range(count):
        v = runs[start + i]
        if v <= 0:
            return False
        total += v
    avg = total / modules
    if avg <= 0:
        return False
    for i in range(count):
        r = runs[start + i] / avg
        if r < 0.55 or r > 1.75:
            return False
    return True


def _ean_verify_check(digits: list[int]) -> bool:
    s = 0
    for i in range(12):
        weight = 3 if ((11 - i) % 2 == 0) else 1
        s += digits[i] * weight
    return digits[12] == (10 - (s % 10)) % 10


def _decode_ean_addon(runs, start: int, run_count: int, module: float) -> Optional[tuple[str, int]]:
    if module <= 0 or run_count < 13:
        return None
    max_digits = 5 if run_count >= 31 else 2
    for digit_count in ((5, 2) if max_digits == 5 else (2,)):
        needed = 5 * digit_count + 3
        if run_count < needed:
            continue
        sampled = (runs[start], runs[start + 1], runs[start + 2])
        if not (module * 0.35 <= sampled[0] <= module * 2.1 and module * 0.35 <= sampled[1] <= module * 2.1
                and module * 1.2 <= sampled[2] <= module * 3.4):
            continue
        pos = 3
        digits: list[int] = []
        parity: list[str] = []
        ok = True
        for i in range(digit_count):
            if i > 0:
                if pos + 1 >= run_count:
                    ok = False
                    break
                gap = (runs[start + pos], runs[start + pos + 1])
                if not (module * 0.35 <= gap[0] <= module * 2.1 and module * 0.35 <= gap[1] <= module * 2.1):
                    ok = False
                    break
                pos += 2
            if pos + 4 > run_count:
                ok = False
                break
            w = runs[start + pos:start + pos + 4]
            total = sum(w)
            if total < module * 4.2 or total > module * 9.8:
                ok = False
                break
            m = _ean_match_left(w)
            if m is None:
                ok = False
                break
            d, is_g = m
            digits.append(d)
            parity.append("G" if is_g else "L")
            pos += 4
        if not ok:
            continue
        if pos < run_count and runs[start + pos] < module * 1.8:
            continue
        value = -1
        if digit_count == 2:
            mapping = {("L", "L"): 0, ("L", "G"): 1, ("G", "L"): 2, ("G", "G"): 3}
            value = mapping.get((parity[0], parity[1]), -1)
        else:
            ps = "".join(parity)
            for cand in range(10):
                if ps == EAN5_PARITY[cand]:
                    value = cand
                    break
        if value < 0:
            continue
        return "".join(str(d) for d in digits), pos
    return None


def decode_ean_runs(runs, start: int, run_count: int):
    if run_count < 59:
        return None
    if start > 0 and runs[start - 1] < max(1.0, runs[start] * 0.8):
        # 前置静区不足，通常是截断纹理
        return None
    if not (_ean_check_guard(runs, start, 3, 3)
            and _ean_check_guard(runs, start + 27, 5, 5)
            and _ean_check_guard(runs, start + 56, 3, 3)):
        return None
    module = (runs[start] + runs[start + 1] + runs[start + 2]) / 3.0
    if module <= 0:
        return None
    digits = [0] * 13
    parity = []
    for left in range(6):
        w = runs[start + 3 + left * 4:start + 3 + left * 4 + 4]
        s = sum(w)
        if s < module * 4.5 or s > module * 9.5:
            return None
        m = _ean_match_left(w)
        if m is None:
            return None
        digits[left + 1] = m[0]
        parity.append("G" if m[1] else "L")
    first = -1
    ps = "".join(parity)
    for cand in range(10):
        if ps == EAN13_PARITY[cand]:
            first = cand
            break
    if first < 0:
        return None
    digits[0] = first
    for right in range(6):
        w = runs[start + 32 + right * 4:start + 32 + right * 4 + 4]
        s = sum(w)
        if s < module * 4.5 or s > module * 9.5:
            return None
        d = _ean_match_right(w)
        if d is None:
            return None
        digits[right + 7] = d
    if not _ean_verify_check(digits):
        return None
    ean13 = "".join(str(d) for d in digits)
    is_upc = digits[0] == 0
    addon = ""
    consumed = 59
    # runs[start+59] 是主码与附加码之间的白色间隔
    if run_count > 60 and runs[start + 59] >= module * 1.8:
        dec = _decode_ean_addon(runs, start + 60, run_count - 60, module)
        if dec is not None:
            addon, addon_used = dec
            consumed = 60 + addon_used
    # 主码/附加码后必须有足够静区，避免反向扫描或符号内部纹理拼出合法校验码
    if consumed < run_count and runs[start + consumed] < module * 3.5:
        return None
    if is_upc:
        return "UPC-A", ean13[1:], consumed, {"module": module, "addon_text": addon}
    return "EAN-13", ean13, consumed, {"module": module, "addon_text": addon}


# ---------------------------------------------------------------------------
# Code 39
# ---------------------------------------------------------------------------

CODE39_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%"
CODE39_ENCODINGS = [
    0x034, 0x121, 0x061, 0x160, 0x031, 0x130, 0x070, 0x025, 0x124, 0x064,
    0x109, 0x049, 0x148, 0x019, 0x118, 0x058, 0x00D, 0x10C, 0x04C, 0x01C,
    0x103, 0x043, 0x142, 0x013, 0x112, 0x052, 0x007, 0x106, 0x046, 0x016,
    0x181, 0x0C1, 0x1C0, 0x091, 0x190, 0x0D0, 0x085, 0x184, 0x0C4, 0x0A8,
    0x0A2, 0x08A, 0x02A,
]
CODE39_ASTERISK = 0x094


def _code39_match_error(runs, start: int, encoding: int, wide_ratio: float):
    total = 0.0
    for i in range(9):
        v = runs[start + i]
        if v <= 0:
            return 1e9, 0.0
        total += v
    if total <= 0:
        return 1e9, 0.0
    narrow = total / (6.0 + 3.0 * wide_ratio)
    if narrow <= 0:
        return 1e9, 0.0
    err = 0.0
    for i in range(9):
        wide = ((encoding >> (8 - i)) & 1) != 0
        exp = wide_ratio if wide else 1.0
        d = runs[start + i] / narrow - exp
        err += -d if d < 0 else d
    return err / 9.0, narrow


def _code39_match_char(runs, start: int):
    best = (1e9, -2, False, 0.0)
    for ratio in (2.0, 2.5, 3.0):
        e, n = _code39_match_error(runs, start, CODE39_ASTERISK, ratio)
        if e < best[0]:
            best = (e, -1, True, n)
        for i, enc in enumerate(CODE39_ENCODINGS):
            e, n = _code39_match_error(runs, start, enc, ratio)
            if e < best[0]:
                best = (e, i, False, n)
    if best[1] == -2 or best[0] > 0.36:
        return None
    return best[1], best[2], best[3]


def decode_code39_runs(runs, start: int, run_count: int):
    if run_count < 19:
        return None
    if start > 0 and runs[start - 1] < max(1.0, runs[start] * 0.8):
        return None
    m = _code39_match_char(runs, start)
    if m is None or not m[1]:
        return None
    narrow = m[2]
    chars: list[str] = []
    pos = 9
    found = False
    while pos < run_count:
        gap = runs[start + pos] / narrow if narrow > 0 else 99.0
        if gap < 0.25 or gap > 2.5:
            return None
        pos += 1
        if pos + 9 > run_count:
            return None
        m = _code39_match_char(runs, start + pos)
        if m is None:
            return None
        idx, is_star, narrow = m
        pos += 9
        if is_star:
            if not chars:
                return None
            found = True
            break
        if idx < 0 or idx >= len(CODE39_ALPHABET):
            return None
        chars.append(CODE39_ALPHABET[idx])
    if not found:
        return None
    if pos < run_count and runs[start + pos] < narrow * 2.0:
        return None
    return "".join(chars), pos, {"module": narrow}


# ---------------------------------------------------------------------------
# ITF
# ---------------------------------------------------------------------------

ITF_PATTERNS = (0x06, 0x11, 0x09, 0x18, 0x05, 0x14, 0x0C, 0x03, 0x12, 0x0A)


def _itf_check_start(runs, start: int):
    vals = runs[start:start + 4]
    if len(vals) < 4 or any(v <= 0 for v in vals):
        return None
    mn, mx = min(vals), max(vals)
    narrow = sum(vals) / 4.0
    if narrow <= 0 or mx > mn * 2.2:
        return None
    err = sum(abs(v / narrow - 1.0) for v in vals) / 4.0
    if err > 0.42:
        return None
    return narrow


def _itf_match_pair(runs, start: int):
    vals = runs[start:start + 10]
    if len(vals) < 10 or any(v <= 0 for v in vals):
        return None
    total = sum(vals)
    if total <= 0:
        return None
    best = (1e9, -1, -1, 0.0)
    for ratio in (2.0, 2.5, 3.0):
        narrow = total / (6.0 + 4.0 * ratio)
        if narrow <= 0:
            continue
        fm = sm = 0
        err = 0.0
        for i in range(10):
            norm = vals[i] / narrow
            wide = norm > (1.0 + ratio) * 0.5
            exp = ratio if wide else 1.0
            err += abs(norm - exp)
            if wide:
                if (i & 1) == 0:
                    fm |= 1 << (4 - i // 2)
                else:
                    sm |= 1 << (4 - (i - 1) // 2)
        first = second = -1
        for d in range(10):
            if ITF_PATTERNS[d] == fm:
                first = d
            if ITF_PATTERNS[d] == sm:
                second = d
        if first < 0 or second < 0:
            continue
        err /= 10.0
        if err < best[0]:
            best = (err, first, second, narrow)
    if best[1] < 0 or best[0] > 0.44:
        return None
    return best[1], best[2], best[3]


def _itf_check_stop(runs, start: int, run_count: int, narrow: float) -> bool:
    if start + 3 > run_count or narrow <= 0:
        return False
    a, b, c = runs[start], runs[start + 1], runs[start + 2]
    if a <= 0 or b <= 0 or c <= 0:
        return False
    if a < narrow * 1.45 or a > narrow * 4.5:
        return False
    if b / narrow < 0.45 or b / narrow > 1.9:
        return False
    if c / narrow < 0.45 or c / narrow > 1.9:
        return False
    if start + 3 < run_count:
        return runs[start + 3] >= narrow * 4.0
    return True


def _itf14_check(digits: list[int]) -> bool:
    s = sum(digits[i] * (3 if (i & 1) == 0 else 1) for i in range(13))
    return digits[13] == (10 - s % 10) % 10


def decode_itf_runs(runs, start: int, run_count: int):
    if run_count < 27:
        return None
    if start > 0 and runs[start - 1] < max(1.0, runs[start] * 0.8):
        return None
    narrow = _itf_check_start(runs, start)
    if narrow is None:
        return None
    digits: list[int] = []
    pos = 4
    found = False
    while pos < run_count:
        if len(digits) >= 4 and _itf_check_stop(runs, start + pos, run_count, narrow):
            found = True
            break
        if len(digits) >= 120 or pos + 10 > run_count:
            return None
        pair = _itf_match_pair(runs, start + pos)
        if pair is None:
            return None
        first, second, pn = pair
        if pn < narrow * 0.55 or pn > narrow * 1.85:
            return None
        digits.extend((first, second))
        pos += 10
    if not found or len(digits) < 4:
        return None
    if len(digits) == 14 and not _itf14_check(digits):
        return None
    return "".join(str(d) for d in digits), pos, {"module": narrow}


# ---------------------------------------------------------------------------
# Codabar
# ---------------------------------------------------------------------------

CODABAR_ALPHABET = "0123456789-$:/.+ABCD"
CODABAR_ENCODINGS = (
    0x03, 0x06, 0x09, 0x60, 0x12, 0x42, 0x21, 0x24, 0x30, 0x48,
    0x0C, 0x18, 0x45, 0x51, 0x54, 0x15, 0x1A, 0x29, 0x0B, 0x0E,
)


def _codabar_match_error(runs, start: int, enc: int, ratio: float):
    total = 0.0
    wide_count = 0
    for i in range(7):
        v = runs[start + i]
        if v <= 0:
            return 1e9, 0.0
        total += v
        if (enc >> (6 - i)) & 1:
            wide_count += 1
    if total <= 0 or wide_count == 0:
        return 1e9, 0.0
    narrow = total / ((7 - wide_count) + wide_count * ratio)
    if narrow <= 0:
        return 1e9, 0.0
    err = 0.0
    for i in range(7):
        wide = bool((enc >> (6 - i)) & 1)
        exp = ratio if wide else 1.0
        err += abs(runs[start + i] / narrow - exp)
    return err / 7.0, narrow


def _codabar_match_char(runs, start: int):
    best = (1e9, -1, 0.0)
    for ratio in (2.0, 2.5, 3.0):
        for i, enc in enumerate(CODABAR_ENCODINGS):
            e, n = _codabar_match_error(runs, start, enc, ratio)
            if e < best[0]:
                best = (e, i, n)
    if best[1] < 0 or best[0] > 0.38:
        return None
    return best[1], best[2]


def decode_codabar_runs(runs, start: int, run_count: int):
    if run_count < 23:
        return None
    if start > 0 and runs[start - 1] < max(1.0, runs[start] * 0.8):
        return None
    m = _codabar_match_char(runs, start)
    if m is None or not (16 <= m[0] <= 19):
        return None
    start_ch, narrow = m
    chars: list[str] = []
    pos = 7
    stop_ch = -1
    while pos < run_count:
        gap = runs[start + pos] / narrow if narrow > 0 else 99.0
        if gap < 0.25 or gap > 2.4:
            return None
        pos += 1
        if pos + 7 > run_count:
            return None
        m = _codabar_match_char(runs, start + pos)
        if m is None:
            return None
        idx, narrow = m
        pos += 7
        if 16 <= idx <= 19:
            if not chars:
                return None
            stop_ch = idx
            break
        chars.append(CODABAR_ALPHABET[idx])
    if stop_ch < 0 or not chars:
        return None
    if pos < run_count and runs[start + pos] < narrow * 1.8:
        return None
    extra = {
        "module": narrow,
        "start_stop": CODABAR_ALPHABET[start_ch] + CODABAR_ALPHABET[stop_ch],
    }
    return "".join(chars), pos, extra


# ---------------------------------------------------------------------------
# 直线提取与扫描
# ---------------------------------------------------------------------------

_DECODERS = (
    ("Code128", decode_code128_runs),
    ("EAN", decode_ean_runs),
    ("Code39", decode_code39_runs),
    ("ITF", decode_itf_runs),
    ("Codabar", decode_codabar_runs),
)


@dataclass
class _LineHit:
    text: str
    symbology: str
    x0: float
    x1: float
    row: float
    module: float
    addon_text: str = ""
    angle: float = 0.0

    @property
    def score(self) -> float:
        return self.module


def _otsu_threshold(values: np.ndarray) -> float:
    if values.size == 0:
        return 128.0
    hist = np.bincount(values.astype(np.uint8).ravel(), minlength=256).astype(np.float64)
    total = hist.sum()
    if total <= 0:
        return 128.0
    sum_total = float(np.dot(np.arange(256), hist))
    w_b = 0.0
    sum_b = 0.0
    best_var = -1.0
    best_t = 127
    for t in range(256):
        w_b += hist[t]
        if w_b <= 0:
            continue
        w_f = total - w_b
        if w_f <= 0:
            break
        sum_b += t * hist[t]
        m_b = sum_b / w_b
        m_f = (sum_total - sum_b) / w_f
        var = w_b * w_f * (m_b - m_f) ** 2
        if var > best_var:
            best_var = var
            best_t = t
    return float(best_t)


def _extract_runs(binary_line: np.ndarray) -> tuple[list[int], int]:
    """把一行布尔图（True=黑）转为从首个黑条开始的条空宽度。"""
    idx = np.flatnonzero(binary_line)
    if idx.size == 0:
        return [], 0
    first = int(idx[0])
    seg = binary_line[first:].astype(np.int8)
    changes = np.flatnonzero(seg[1:] != seg[:-1]) + 1
    bounds = np.concatenate(([0], changes, [seg.size]))
    widths = np.diff(bounds).astype(int).tolist()
    # 如果最后一个 run 是白色，保留它作为右侧静区；否则补 0 也可以
    return widths, first


def _scan_runs(runs: list[int], first_x: float, row_y: float, angle: float,
               enabled: Optional[set[str]], collect: list[_LineHit]) -> None:
    n = len(runs)
    if n < 13:
        return
    i = 0
    # runs[0] 一定为黑；黑条只出现在偶数下标
    while i < n:
        remain = n - i
        if remain < 13:
            break
        # 前导静区粗筛：前面白条至少占本段窄条宽度的 0.8 倍
        prev_white = runs[i - 1] if i > 0 else 10 ** 9
        local_min = min(runs[i:i + 12]) if remain >= 12 else 1
        if i > 0 and prev_white < max(1.0, local_min * 0.8):
            i += 2
            continue
        hit = None
        # 根据起始模板误差排序尝试，通常 Code128 / EAN 最常见
        for name, fn in _DECODERS:
            if enabled is not None and name not in enabled:
                continue
            try:
                res = fn(runs, i, remain)
            except Exception:
                res = None
            if res is None:
                continue
            if name == "EAN":
                sym, text, consumed, extra = res
                if enabled is not None and sym not in enabled and "EAN" not in enabled:
                    continue
            else:
                sym, text, consumed, extra = name, res[0], res[1], res[2]
            # 文本合理性过滤：拒绝控制字符/非可打印字符，避免噪声误识别
            if len(text) < 3:
                continue
            if any(ord(ch) < 32 or ord(ch) > 126 for ch in text):
                continue
            if sym == "Code39" and not all(ch in CODE39_ALPHABET for ch in text):
                continue
            x0 = first_x + float(sum(runs[:i]))
            x1 = x0 + float(sum(runs[i:i + consumed]))
            hit = _LineHit(text=text, symbology=sym, x0=x0, x1=x1, row=row_y,
                           module=float(extra.get("module", 1.0)),
                           addon_text=str(extra.get("addon_text", "")), angle=angle)
            collect.append(hit)
            # 跳过本次成功符号，避免在码内部重复触发；符号消耗奇数个行程时
            # 需额外跳过紧随其后的白色静区，保证下一次从黑色行程（偶数下标）开始
            i += max(2, consumed)
            if i & 1:
                i += 1
            break
        if hit is None:
            i += 2


def _line_variants(line: np.ndarray):
    """返回若干条二值化结果（原始 Otsu、局部均值去光照）。"""
    t = _otsu_threshold(line)
    yield line <= t
    # 局部去光照：line - 局部均值，适合阴影梯度
    n = line.size
    win = max(15, min(101, n // 10))
    if win % 2 == 0:
        win += 1
    cs = np.concatenate(([0.0], np.cumsum(line.astype(np.float64))))
    half = win // 2
    idx = np.arange(n)
    lo = np.maximum(0, idx - half)
    hi = np.minimum(n, idx + half + 1)
    local = (cs[hi] - cs[lo]) / (hi - lo)
    residual = line.astype(np.float64) - local
    rmin, rmax = float(residual.min()), float(residual.max())
    if rmax - rmin > 8.0:
        scaled = np.clip((residual - rmin) / (rmax - rmin) * 255.0, 0, 255).astype(np.uint8)
        tr = _otsu_threshold(scaled)
        yield scaled <= tr


def _scan_image_angle(gray: np.ndarray, angle: float, enabled: Optional[set[str]],
                      collect: list[_LineHit], rows: Optional[int] = None,
                      budget_hits: int = 24) -> None:
    if angle != 0.0:
        im = Image.fromarray(gray)
        # PIL 的 rotate 为逆时针角度；正负都扫描，故符号方向无关
        gray = np.asarray(im.rotate(angle, resample=Image.BILINEAR, expand=True, fillcolor=255), dtype=np.uint8)
    h, w = gray.shape
    if h <= 0 or w <= 0:
        return
    count = rows if rows is not None else (17 if h < 500 else 25)
    # 扫描线覆盖主体区域并略做抖动，避免条码边界/污损恰好落在扫描线上
    ys = np.linspace(int(h * 0.08), int(h * 0.92), count).astype(int)
    for y in ys:
        if y < 0 or y >= h:
            continue
        line = gray[y, :]
        if line.size < 20:
            continue
        for binary in _line_variants(line):
            runs, first = _extract_runs(binary)
            if not runs:
                continue
            _scan_runs(runs, first, float(y), angle, enabled, collect)
            # 反向扫描（支持倒置一维码）
            runs_rev, first_rev = _extract_runs(binary[::-1])
            if runs_rev:
                _scan_runs(runs_rev, float(w - first_rev), float(y), angle, enabled, collect)
            if len(collect) >= budget_hits:
                return


def _cluster_hits(hits: list[_LineHit]) -> list[tuple[_LineHit, list[_LineHit]]]:
    """按文本聚合扫描线命中，并返回按支持度排序的簇。"""
    groups: dict[tuple[str, str], list[_LineHit]] = {}
    for h in hits:
        groups.setdefault((h.symbology, h.text), []).append(h)
    out = []
    for items in groups.values():
        # 取模块尺度中位数最大的作为代表（通常最清晰）；同一条码在部分扫描线上
        # 可能未识别附加码，优先选择带有附加码文本的命中。
        items_sorted = sorted(items, key=lambda h: (0 if h.addon_text else 1, -h.module, abs(h.angle)))
        out.append((items_sorted[0], items))
    out.sort(key=lambda g: (-len(g[1]), -g[0].module))
    return out


def _is_random_noise(gray: np.ndarray) -> bool:
    """低成本整图随机噪声预筛：纯随机二值噪点的横纵邻域一致率都贴近 50%。

    真实条码、二维码以及照片场景的二值图至少有一个方向存在大面积连续区域，
    横纵一致率会明显高于 0.55；随机噪声上执行多角度多扫描线一维码匹配会白耗数秒。
    """
    if gray.size == 0 or gray.shape[0] < 8 or gray.shape[1] < 8:
        return False
    th = _otsu_threshold(gray.ravel())
    binary = gray <= th
    step = max(1, binary.shape[0] // 300)
    sample = binary[::step]
    if sample.shape[0] < 4 or sample.shape[1] < 4:
        return False
    vertical = float((sample[1:] == sample[:-1]).mean())
    horizontal = float((sample[:, 1:] == sample[:, :-1]).mean())
    return 0.46 <= vertical <= 0.54 and 0.46 <= horizontal <= 0.54


def _oned_enabled_filter(enabled_types):
    """把 enabled_types 规范化为内部解码器集合与结果码制集合。"""
    if not enabled_types:
        return None, None
    raw_items = [enabled_types] if isinstance(enabled_types, str) else list(enabled_types)
    decoders: set[str] = set()
    result_syms: set[str] = set()
    for raw in raw_items:
        low = str(raw).strip().lower()
        if not low:
            continue
        if low in ("1d", "oned", "barcode", "all"):
            return None, None
        if low in ("code128", "code 128", "code-128"):
            decoders.add("Code128")
            result_syms.add("Code128")
        elif low == "ean":
            decoders.add("EAN")
            result_syms.update(("EAN-13", "UPC-A"))
        elif low in ("ean-13", "ean13", "ean_13"):
            decoders.add("EAN")
            result_syms.add("EAN-13")
        elif low in ("upc-a", "upca", "upc_a", "upc"):
            decoders.add("EAN")
            result_syms.add("UPC-A")
        elif low in ("code39", "code 39", "code-39"):
            decoders.add("Code39")
            result_syms.add("Code39")
        elif low in ("itf", "itf-14", "itf14"):
            decoders.add("ITF")
            result_syms.add("ITF")
        elif low in ("codabar",):
            decoders.add("Codabar")
            result_syms.add("Codabar")
    return decoders, (result_syms or None)


def decode_oned(gray_or_image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    """识别图像中的一维码并返回按可信度排序的结果。"""
    opts = options or DecodeOptions()
    enabled, allowed_syms = _oned_enabled_filter(opts.enabled_types)
    if enabled is not None and not enabled:
        return []
    gray = gray_or_image if isinstance(gray_or_image, np.ndarray) and gray_or_image.ndim == 2 \
        else load_gray(gray_or_image)
    if _is_random_noise(gray):
        return []
    effort = (opts.effort or "balanced").lower()
    if effort == "fast":
        angles = [0.0, 90.0, 270.0, 180.0, 12.0, -12.0, 35.0, -35.0]
        rows = 13
    elif effort == "deep":
        angles = [0.0, 90.0, 270.0, 180.0, 5.0, -5.0, 10.0, -10.0, 15.0, -15.0, 20.0, -20.0,
                  25.0, -25.0, 30.0, -30.0, 35.0, -35.0, 40.0, -40.0, 45.0, -45.0,
                  55.0, -55.0, 65.0, -65.0, 75.0, -75.0, 8.0, -8.0, 18.0, -18.0, 28.0, -28.0]
        rows = 33
    else:
        angles = [0.0, 90.0, 270.0, 180.0, 12.0, -12.0, 35.0, -35.0, 30.0, -30.0, 45.0, -45.0,
                  15.0, -15.0, 20.0, -20.0, 8.0, -8.0]
        rows = 21
    hits: list[_LineHit] = []
    needed = 1 if not opts.multi else max(2, opts.max_results or 8)
    for idx, angle in enumerate(angles):
        _scan_image_angle(gray, angle, enabled, hits, rows=rows, budget_hits=48)
        clusters = _cluster_hits(hits)
        # 单码/多码都先尝试提前结束：至少一个高支持度结果且覆盖所有角度的一半
        if clusters:
            strong = [c for c in clusters if len(c[1]) >= max(3, rows // 4)]
            if len(strong) >= needed and idx >= 1:
                break
            # 提前结束只按后续结果过滤同样会接受的支持度门槛判定，避免低支持度噪声簇
            # 在过滤前触发提前结束，导致真正的旋转条码尚未扫描到就被截断。
            if idx >= 3 and len(clusters) >= needed and all(len(c[1]) >= 3 for c in clusters[:needed]):
                break
    clusters = _cluster_hits(hits)
    results: list[BarcodeResult] = []
    # 过滤低支持度与明显误检（至少 1 条线且文本合理；多个角度下通常支持度更高）
    for rep, items in clusters:
        # 模块过小（模糊/噪声条纹）或支持度不足时拒绝，避免误把噪声/二维码纹理当一维码
        if rep.module < 1.5:
            continue
        checksummed = rep.symbology.startswith("EAN") or rep.symbology == "UPC-A" or rep.symbology == "Code128"
        min_support = 3 if checksummed else 4
        if len(items) < min_support:
            continue
        xs0 = min(i.x0 for i in items)
        xs1 = max(i.x1 for i in items)
        ys = [i.row for i in items]
        # 用第一条命中的角度与位置给出近似四角
        y0 = min(ys)
        y1 = max(ys)
        if y1 - y0 < 4:
            y1 = y0 + max(4.0, rep.module * 8)
        if rep.angle in (90.0, 270.0, -90.0, 180.0) or abs(rep.angle) >= 75:
            # 旋转坐标只作近似展示
            pass
        pts = ((xs0, y0), (xs1, y0), (xs1, y1), (xs0, y1))
        results.append(BarcodeResult(
            text=rep.text,
            symbology=rep.symbology,
            raw_bytes=rep.text.encode("utf-8", "replace"),
            points=pts,
            orientation=int(round(rep.angle)) % 360,
            addon_text=rep.addon_text,
            extra={"support": len(items), "module": rep.module},
        ))
    if allowed_syms is not None:
        results = [item for item in results if item.symbology in allowed_syms]
    if not opts.multi:
        results = results[:1]
    elif opts.max_results and opts.max_results > 0:
        results = results[:opts.max_results]
    return results


__all__ = [
    "decode_oned",
    "decode_code128_runs",
    "decode_ean_runs",
    "decode_code39_runs",
    "decode_itf_runs",
    "decode_codabar_runs",
]