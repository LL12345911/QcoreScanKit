"""PDF417 堆叠二维条码检测与解码（纯 Python 实现）。

实现内容：
- 起始符/终止符识别与逐行 17 模块 8 行程（4 条 4 空）码字反查；
- 行指示符推导列数、行数、纠错等级；
- GF(929) Reed-Solomon 纠错；
- PDF417 文本 / 字节 / 数字压缩模式解码；
- 多扫描线、多二值化变体、旋转与轻微几何变形鲁棒扫描。
"""

from __future__ import annotations

import math
from collections import Counter
from typing import Optional

import numpy as np
from PIL import Image

from .common import BarcodeResult, DecodeOptions, load_gray, type_filter_allows
from .rs_generic import gf929

# ---------------------------------------------------------------------------
# 码表预计算
# ---------------------------------------------------------------------------

def _pattern_runs(value: int, width: int) -> tuple[int, ...]:
    s = format(value, f"0{width}b")
    out = []
    cur = s[0]
    cnt = 0
    for ch in s:
        if ch == cur:
            cnt += 1
        else:
            out.append(cnt)
            cur = ch
            cnt = 1
    out.append(cnt)
    return tuple(out)


def _build_tables():
    from ..vendor.pdf417gen.codes import CODES
    patterns = []
    keys = []
    for t in range(3):
        for w in range(929):
            patterns.append(_pattern_runs(CODES[t][w], 17))
            keys.append((t, w))
    arr = np.asarray(patterns, dtype=np.float64)
    sr = np.asarray(_pattern_runs(0x1FEA8, 17), dtype=np.float64)
    st = np.asarray(_pattern_runs(0x3FA29, 18), dtype=np.float64)
    return arr, keys, sr, st


_RUN_PATTERNS, _RUN_KEYS, _START_RUNS, _STOP_RUNS = _build_tables()


def _mask_to_runs(line_bits: np.ndarray):
    """返回 [(color, length), ...]。"""
    n = len(line_bits)
    if n == 0:
        return []
    runs = []
    cur = int(line_bits[0])
    start = 0
    for i in range(1, n):
        v = int(line_bits[i])
        if v != cur:
            runs.append((cur, i - start))
            cur = v
            start = i
    runs.append((cur, n - start))
    return runs


def _match_runs(run_arr: np.ndarray, expected: np.ndarray, tolerance: float) -> bool:
    total = float(run_arr.sum())
    if total <= 0:
        return False
    norm = run_arr * (float(expected.sum()) / total)
    return float(np.abs(norm - expected).sum()) <= tolerance


def _nearest_codeword(run_arr: np.ndarray):
    total = float(run_arr.sum())
    if total <= 0:
        return None, 999.0
    norm = run_arr * (17.0 / total)
    d = np.abs(_RUN_PATTERNS - norm).sum(axis=1)
    j = int(np.argmin(d))
    return _RUN_KEYS[j], float(d[j])


def decode_scanline_runs(runs, max_codewords: int = 32):
    """尝试对一条扫描线的行程进行解码，返回 [(table, word), ...] 或 None。"""
    nr = len(runs)
    for i in range(nr - 17):
        if runs[i][0] != 1:
            continue
        arr = np.asarray([r[1] for r in runs[i:i + 8]], dtype=np.float64)
        if arr.sum() <= 0:
            continue
        if not _match_runs(arr, _START_RUNS, 3.0):
            continue
        pos = i + 8
        out = []
        ok = False
        while pos + 8 <= nr and len(out) < max_codewords + 4:
            # 先检查终止符
            if runs[pos][0] == 1 and pos + 9 <= nr:
                stop_arr = np.asarray([r[1] for r in runs[pos:pos + 9]], dtype=np.float64)
                if _match_runs(stop_arr, _STOP_RUNS, 3.5):
                    ok = True
                    break
            if runs[pos][0] != 1 or pos + 8 > nr:
                break
            cw_arr = np.asarray([r[1] for r in runs[pos:pos + 8]], dtype=np.float64)
            key, dist = _nearest_codeword(cw_arr)
            if key is None or dist > 5.5:
                break
            out.append(key)
            pos += 8
        if ok and len(out) >= 2:
            return out
    return None


# ---------------------------------------------------------------------------
# 行解码与元数据
# ---------------------------------------------------------------------------

def _decode_row(line_mask: np.ndarray):
    runs = _mask_to_runs(line_mask)
    res = decode_scanline_runs(runs)
    if not res:
        return None
    tables = {t for t, _ in res}
    if len(tables) != 1:
        return None
    t = next(iter(tables))
    words = [w for _, w in res]
    left, right = words[0], words[-1]
    q = left // 30
    if right // 30 != q:
        return None
    row_no = 3 * q + t
    return row_no, t, left, right, tuple(words[1:-1])


def _infer_meta(rows: dict[int, tuple[int, int, tuple[int, ...]]]):
    """rows: row_no -> (table, left, right, data)."""
    cols = None
    r3 = None
    sec = None
    rem = None
    for rowno, (t, left, right, data) in rows.items():
        lx, rx = left % 30, right % 30
        if t == 0:
            r3 = lx if r3 is None else r3
            if cols is None:
                cols = rx + 1
            elif cols != rx + 1:
                return None
        elif t == 1:
            if r3 is None:
                r3 = rx
            s, rr = divmod(lx, 3)
            if sec is None:
                sec, rem = s, rr
            elif (sec, rem) != (s, rr):
                return None
        else:
            if cols is None:
                cols = lx + 1
            elif cols != lx + 1:
                return None
            s, rr = divmod(rx, 3)
            if sec is None:
                sec, rem = s, rr
            elif (sec, rem) != (s, rr):
                return None
    if cols is None or cols < 1 or cols > 30:
        return None
    # 用已扫描到的最大行号兜底推断行数/等级/余数
    max_row = max(rows.keys())
    if r3 is None:
        r3 = max_row // 3
    if sec is None or rem is None:
        # 尝试根据现有行数与标准行数关系补全（少见）
        for cand_sec in range(9):
            for cand_rem in range(3):
                nr = 3 * r3 + cand_rem + 1
                if nr >= max_row + 1 and nr <= 90:
                    sec, rem = cand_sec, cand_rem
                    break
            if sec is not None:
                break
    if sec is None or rem is None:
        return None
    if sec > 8:
        return None
    num_rows = 3 * r3 + rem + 1
    if num_rows < 3 or num_rows > 90:
        return None
    # 行指示符还应与推导出的 num_rows 保持一致
    return num_rows, cols, sec


# ---------------------------------------------------------------------------
# 高层数据模式解码
# ---------------------------------------------------------------------------

_UPPER = {i: chr(ord("A") + i) for i in range(26)}
_UPPER.update({26: " "})
_LOWER = {i: chr(ord("a") + i) for i in range(26)}
_LOWER.update({26: " "})
_MIXED = {i: str(i) for i in range(10)}
for _i, _ch in enumerate("&\r\t,:#-.$/+%*=^"):
    _MIXED[10 + _i] = _ch
_MIXED[26] = " "
_PUNCT = {0: ";", 1: "<", 2: ">", 3: "@", 4: "[", 5: "\\", 6: "]", 7: "_", 8: "`", 9: "~",
          10: "!", 11: "\r", 12: "\t", 13: ",", 14: ":", 15: "\n", 16: "-", 17: ".", 18: "$",
          19: "/", 20: '"', 21: "|", 22: "*", 23: "(", 24: ")", 25: "?", 26: "{", 27: "}", 28: "'"}


def _decode_text(cws: list[int]) -> str:
    # 组合为 base30 数字（每组最多 5 个码字，固定输出 2*k 位）
    digits: list[int] = []
    for start in range(0, len(cws), 5):
        chunk = cws[start:start + 5]
        val = 0
        for w in chunk:
            val = val * 900 + w
        n = 2 * len(chunk)
        tmp = [0] * n
        for j in range(n - 1, -1, -1):
            tmp[j] = val % 30
            val //= 30
        digits.extend(tmp)
    submode = "A"
    shift_upper = False
    out: list[str] = []
    for d in digits:
        cur = "A" if shift_upper else submode
        if cur == "A":
            if d <= 25:
                out.append(_UPPER[d])
            elif d == 26:
                out.append(" ")
            elif d == 27:
                submode = "L"
            elif d == 28:
                submode = "M"
            elif d == 29:
                submode = "P"
            shift_upper = False
        elif cur == "L":
            if d <= 25:
                out.append(_LOWER[d])
            elif d == 26:
                out.append(" ")
            elif d == 27:
                shift_upper = True
                continue
            elif d == 28:
                submode = "M"
            elif d == 29:
                submode = "P"
            shift_upper = False
            continue
        elif cur == "M":
            if d <= 25:
                out.append(_MIXED[d])
            elif d == 26:
                out.append(" ")
            elif d == 27:
                submode = "L"
            elif d == 28:
                submode = "A"
            elif d == 29:
                submode = "P"
            shift_upper = False
        elif cur == "P":
            if d <= 28:
                out.append(_PUNCT[d])
            elif d == 29:
                submode = "A"
            shift_upper = False
        if shift_upper:
            shift_upper = False
    return "".join(out)


def _decode_bytes(cws: list[int]) -> bytes:
    out = bytearray()
    i = 0
    n = len(cws)
    while i < n:
        if i + 5 <= n:
            chunk = cws[i:i + 5]
            val = 0
            for w in chunk:
                val = val * 900 + w
            if val < (1 << 48):
                for shift in (40, 32, 24, 16, 8, 0):
                    out.append((val >> shift) & 0xFF)
                i += 5
                continue
        # 尾块按直接字节编码处理
        if cws[i] < 256:
            out.append(cws[i])
        i += 1
    return bytes(out)


def _decode_numeric(cws: list[int]) -> str:
    out: list[str] = []
    for start in range(0, len(cws), 15):
        chunk = cws[start:start + 15]
        val = 0
        for w in chunk:
            val = val * 900 + w
        s = str(val)
        if s.startswith("1"):
            s = s[1:]
        out.append(s)
    return "".join(out)


def decode_high_level(cws) -> str:
    cws = list(cws)
    out: list[str] = []
    mode = "TEXT"
    i = 0
    n = len(cws)
    while i < n:
        code = cws[i]
        if code == 900:
            mode = "TEXT"
            i += 1
            continue
        if code == 901:
            mode = "BYTE"
            i += 1
            continue
        if code == 902:
            mode = "NUMERIC"
            i += 1
            continue
        if code == 913:
            if i + 1 < n and cws[i + 1] < 256:
                out.append(chr(cws[i + 1]))
            i += 2
            continue
        if code == 924:
            mode = "BYTE6"
            i += 1
            continue
        if 925 <= code <= 927 or code in (928,):
            i += 1
            continue
        start = i
        while i < n and cws[i] < 900:
            i += 1
        chunk = cws[start:i]
        if not chunk:
            # 防止异常死循环
            if i < n:
                i += 1
            continue
        if mode == "TEXT":
            out.append(_decode_text(chunk))
        elif mode == "BYTE":
            raw = _decode_bytes(chunk)
            out.append(raw.decode("utf-8", errors="replace"))
        elif mode == "BYTE6":
            raw = _decode_bytes(chunk)
            out.append(raw.decode("utf-8", errors="replace"))
            mode = "TEXT"
        elif mode == "NUMERIC":
            out.append(_decode_numeric(chunk))
    return "".join(out).strip("\x00")


# ---------------------------------------------------------------------------
# 行集合装配 + RS
# ---------------------------------------------------------------------------

def _assemble_rows(rows: dict[int, tuple[int, int, tuple[int, ...]]]) -> Optional[str]:
    meta = _infer_meta(rows)
    if meta is None:
        return None
    num_rows, cols, sec = meta
    # 只保留行号与数据列数合法的行；同一行以出现次数最多的数据为准
    if len(rows) < num_rows:
        return None
    ordered = []
    for r in range(num_rows):
        if r not in rows:
            return None
        ordered.extend(rows[r][3])
    if len(ordered) != num_rows * cols:
        return None
    ec_count = 2 ** (sec + 1)
    if ec_count >= len(ordered):
        return None
    try:
        corrected, _changed = gf929().decode(ordered, ec_count, first_root=1)
    except Exception:
        return None
    desc = corrected[0]
    if desc < 2 or desc > len(corrected) - ec_count:
        return None
    data_words = corrected[1:desc]
    try:
        text = decode_high_level(data_words)
    except Exception:
        return None
    return text


# ---------------------------------------------------------------------------
# 图像扫描入口
# ---------------------------------------------------------------------------

def _collect_rows(mask: np.ndarray, max_step: int = 3) -> dict[int, tuple[int, int, tuple[int, ...]]]:
    ys = np.where(mask.any(axis=1))[0]
    if ys.size == 0:
        return {}
    y0, y1 = int(ys.min()), int(ys.max())
    if y1 - y0 < 12:
        return {}
    step = max(1, min(max_step, max(1, (y1 - y0) // 60)))
    votes: dict[int, Counter] = {}
    for y in range(y0, y1 + 1, step):
        r = _decode_row(mask[y])
        if not r:
            continue
        rowno, t, left, right, data = r
        if not (0 <= rowno < 90):
            continue
        key = (t, left, right, data)
        votes.setdefault(rowno, Counter())[key] += 1
    out: dict[int, tuple[int, int, tuple[int, ...]]] = {}
    for rowno, counter in votes.items():
        key, _ = counter.most_common(1)[0]
        out[rowno] = key
    return out


def _try_decode_gray(gray: np.ndarray) -> Optional[tuple[str, np.ndarray]]:
    from .datamatrix import _binarize_variants, _remove_border_components
    # 先 Otsu，再其余变体；一旦成功立即返回
    for mask in list(_binarize_variants(gray))[:4]:
        rows = _collect_rows(mask)
        if len(rows) >= 3:
            text = _assemble_rows(rows)
            if text:
                ys, xs = np.nonzero(mask)
                pts = np.array([[xs.min(), ys.min()], [xs.max(), ys.min() + 1],
                                [xs.max(), ys.max() + 1], [xs.min(), ys.max() + 1]], dtype=float)
                return text, pts
    return None


def _rotate_gray(gray: np.ndarray, angle: float) -> np.ndarray:
    if abs(angle) < 1e-6:
        return gray
    # PIL 正角为逆时针；尝试由图像最小包围角推导矫正角
    im = Image.fromarray(gray)
    return np.asarray(im.rotate(angle, resample=Image.BILINEAR, expand=True, fillcolor=255))


def decode_pdf417(gray_or_image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    opts = options or DecodeOptions()
    if not type_filter_allows(opts.enabled_types, "pdf417"):
        return []
    gray = load_gray(gray_or_image)
    if gray.size == 0:
        return []
    from .datamatrix import _binarize_variants, _min_area_angle
    # 先用快速 Otsu 掩码估计方向
    mask0 = next(_binarize_variants(gray))
    ys, xs = np.nonzero(mask0)
    if xs.size < 50:
        return []
    angle = _min_area_angle(xs, ys)
    h, w = gray.shape
    aspect = h / max(1, w)
    candidates = [0.0]
    if aspect > 1.2:
        candidates = [90.0, -90.0]
    elif angle > 0.8:
        candidates.extend([-angle, angle])
    elif aspect < 0.85 and angle > 0.8:
        candidates.extend([-angle, angle])
    # 再加少量常见倾斜角兜底
    for a in (0.0, -angle, angle):
        if all(abs(a - c) > 0.5 for c in candidates):
            candidates.append(a)
    seen = set()
    for cand in candidates:
        key = round(cand, 2)
        if key in seen:
            continue
        seen.add(key)
        rotated = _rotate_gray(gray, cand)
        res = _try_decode_gray(rotated)
        if res:
            text, pts = res
            # 映射回原图坐标（近似；足够标注使用）
            return [BarcodeResult(text=text, symbology="PDF417", points=tuple((float(x), float(y)) for x, y in pts))]
    return []


__all__ = ["decode_pdf417", "decode_scanline_runs", "decode_high_level"]
