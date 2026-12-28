"""Data Matrix (ECC200) 纯 Python 检测、采样与解码。

参考 iOS `QC2DDMEncode` / `QCDMZXDetector` 与 ZXing Data Matrix 规则实现：
- 几何检测：对暗像素主轴做最小面积旋转、四角透视采样，兼容旋转/歪斜/透视/褶皱；
- 码字还原：按 `_dm_place_bits` 相同 Utah/角落布局反向提取 8 bit 码字；
- 纠错：GF(256, 0x12D) Reed-Solomon，支持局部遮挡擦除；
- 数据流：ASCII、数字对、C40/Text、Base256、ECI、Upper Shift、FNC1 等。
"""

from __future__ import annotations

import math
from typing import Optional, Sequence

import numpy as np
from PIL import Image

from .common import BarcodeResult, DecodeOptions, load_gray, sample_bilinear, type_filter_allows
from .rs_generic import RSField, gf256_0x12d
from ..barcode_gen import _DM_SYMBOLS

# size, region, regH, regV, dataCW, eccCW, blocks
DM_SYMBOLS = {s[0]: s for s in _DM_SYMBOLS}

_DM_RS = gf256_0x12d()


# ---------------------------------------------------------------------------
# 放置映射（与 barcode_gen._dm_place_bits 完全一致，返回每个数据位对应的
# 码字序号和 bit 序号）
# ---------------------------------------------------------------------------


def dm_build_placement_map(nrow: int, ncol: int, total_cw: int):
    mapping = [[None] * ncol for _ in range(nrow)]

    def has_bit(col: int, row: int) -> bool:
        if col < 0 or row < 0 or col >= ncol or row >= nrow:
            return True
        return mapping[row][col] is not None

    def module(row: int, col: int, pos: int, bit: int) -> None:
        if pos < 0 or pos >= total_cw:
            return
        if row < 0:
            row += nrow
            col += 4 - ((nrow + 4) % 8)
        if col < 0:
            col += ncol
            row += 4 - ((ncol + 4) % 8)
        if 0 <= row < nrow and 0 <= col < ncol:
            mapping[row][col] = (pos, bit)

    def utah(row: int, col: int, pos: int) -> None:
        module(row - 2, col - 2, pos, 0)
        module(row - 2, col - 1, pos, 1)
        module(row - 1, col - 2, pos, 2)
        module(row - 1, col - 1, pos, 3)
        module(row - 1, col, pos, 4)
        module(row, col - 2, pos, 5)
        module(row, col - 1, pos, 6)
        module(row, col, pos, 7)

    def corner1(pos):
        module(nrow - 1, 0, pos, 0); module(nrow - 1, 1, pos, 1); module(nrow - 1, 2, pos, 2)
        module(0, ncol - 2, pos, 3); module(0, ncol - 1, pos, 4)
        module(1, ncol - 1, pos, 5); module(2, ncol - 1, pos, 6); module(3, ncol - 1, pos, 7)

    def corner2(pos):
        module(nrow - 3, 0, pos, 0); module(nrow - 2, 0, pos, 1); module(nrow - 1, 0, pos, 2)
        module(0, ncol - 4, pos, 3); module(0, ncol - 3, pos, 4); module(0, ncol - 2, pos, 5)
        module(0, ncol - 1, pos, 6); module(1, ncol - 1, pos, 7)

    def corner3(pos):
        module(nrow - 3, 0, pos, 0); module(nrow - 2, 0, pos, 1); module(nrow - 1, 0, pos, 2)
        module(0, ncol - 2, pos, 3); module(0, ncol - 1, pos, 4)
        module(1, ncol - 1, pos, 5); module(2, ncol - 1, pos, 6); module(3, ncol - 1, pos, 7)

    def corner4(pos):
        module(nrow - 1, 0, pos, 0); module(nrow - 1, ncol - 1, pos, 1)
        module(0, ncol - 3, pos, 2); module(0, ncol - 2, pos, 3); module(0, ncol - 1, pos, 4)
        module(1, ncol - 3, pos, 5); module(1, ncol - 2, pos, 6); module(1, ncol - 1, pos, 7)

    pos = 0
    row, col = 4, 0
    while True:
        if row == nrow and col == 0:
            corner1(pos); pos += 1
        if row == nrow - 2 and col == 0 and (ncol % 4) != 0:
            corner2(pos); pos += 1
        if row == nrow - 2 and col == 0 and (ncol % 8) == 4:
            corner3(pos); pos += 1
        if row == nrow + 4 and col == 2 and (ncol % 8) == 0:
            corner4(pos); pos += 1
        while True:
            if row < nrow and col >= 0 and not has_bit(col, row):
                utah(row, col, pos); pos += 1
            row -= 2
            col += 2
            if not (row >= 0 and col < ncol):
                break
        row += 1
        col += 3
        while True:
            if row >= 0 and col < ncol and not has_bit(col, row):
                utah(row, col, pos); pos += 1
            row += 2
            col -= 2
            if not (row < nrow and col >= 0):
                break
        row += 3
        col += 1
        if not (row < nrow or col < ncol):
            break
    return mapping


# ---------------------------------------------------------------------------
# 数据流解码
# ---------------------------------------------------------------------------


def _dm_decode_c40(cws: list[int], pos: int, text_mode: bool) -> tuple[str, int]:
    basic = " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" if not text_mode else " 0123456789abcdefghijklmnopqrstuvwxyz"
    shift2 = "!\"#$%&'()*+,-./:;<=>?@[\\]^_" if not text_mode else "!\"#$%&'()*+,-./:;<=>?@[\\]^_"
    shift3 = "`abcdefghijklmnopqrstuvwxyz{|}~\x7f" if not text_mode else "`ABCDEFGHIJKLMNOPQRSTUVWXYZ{|}~\x7f"
    values: list[int] = []
    i = pos
    while i + 1 < len(cws):
        v = (cws[i] << 8) + cws[i + 1] - 1
        i += 2
        if v < 0:
            break
        values.extend(((v // 1600) % 40, (v // 40) % 40, v % 40))
    chars: list[str] = []
    upper = False
    shift = 0
    for val in values:
        if val < 3 and shift == 0:
            if val == 0:
                shift = 1
            elif val == 1:
                shift = 2
            else:
                shift = 3
            continue
        if shift == 1:
            chars.append(chr(val))
            shift = 0
        elif shift == 2:
            chars.append(shift2[val] if val < len(shift2) else " ")
            shift = 0
        elif shift == 3:
            chars.append(shift3[val] if val < len(shift3) else " ")
            shift = 0
        else:
            if val < 3:
                chars.append("\x00"[:val])
            elif val < len(basic):
                ch = basic[val]
                if upper:
                    ch = ch.upper() if text_mode else ch
                    upper = False
                chars.append(ch)
            else:
                break
        # Upper Shift (235) 在 C40 中由上一个 ASCII 模式发射，简单处理：值 2 的 shift 后若遇到
        # 235 已在 ASCII 流程转换，此处无需处理
    return "".join(chars), i


def _dm_unrandomize_255(cw: int, pos: int) -> int:
    pseudo = ((149 * pos) % 255) + 1
    val = cw - pseudo
    if val < 0:
        val += 256
    return val


def _dm_unrandomize_256(cw: int, pos: int) -> int:
    pseudo = ((149 * pos) % 255) + 1
    val = cw - pseudo
    if val < 0:
        val += 256
    return val


def dm_decode_data(cws: Sequence[int]) -> str:
    out: list[int] = []
    i = 0
    n = len(cws)
    upper_shift = False
    mode = "ascii"
    while i < n:
        cw = int(cws[i])
        if mode == "base256":
            length = 0
            if i + 1 < n:
                length = _dm_unrandomize_256(int(cws[i]), i + 1)
            if length == 0:
                length = n - i - 1
            i += 1
            for k in range(length):
                if i + k < n:
                    out.append(_dm_unrandomize_256(int(cws[i + k]), i + k + 1))
            i += length
            mode = "ascii"
            continue
        if cw == 129:
            break
        if 1 <= cw <= 128:
            val = cw - 1
            if upper_shift:
                val += 128
                upper_shift = False
                out.append(val)
            else:
                out.append(val)
            i += 1
        elif 130 <= cw <= 229:
            v = cw - 130
            out.append(48 + v // 10)
            out.append(48 + v % 10)
            i += 1
        elif cw == 230:  # C40
            text, ni = _dm_decode_c40(list(cws), i + 1, False)
            out.extend(text.encode("utf-8", "replace"))
            # C40 以 254 结束：简化处理，直接消费到 254 或末尾；这里定位到 254
            try:
                j = list(cws).index(254, i + 1)
                i = j + 1
            except ValueError:
                i = ni
        elif cw == 239:  # Text
            text, ni = _dm_decode_c40(list(cws), i + 1, True)
            out.extend(text.encode("utf-8", "replace"))
            try:
                j = list(cws).index(254, i + 1)
                i = j + 1
            except ValueError:
                i = ni
        elif cw == 231:  # Base 256
            mode = "base256"
            i += 1
        elif cw == 235:  # Upper Shift
            upper_shift = True
            i += 1
        elif cw == 241:  # ECI
            i += 1
            if i < n:
                first = int(cws[i])
                i += 1
                if first >= 128:
                    i += 1
        elif cw == 232:  # FNC1
            out.append(0x1D)
            i += 1
        elif cw in (233, 234):
            i += 3 if cw == 233 else 1
        elif cw == 236:
            out.extend(b"[)>\x1e05\x1d")
            i += 1
        elif cw == 237:
            out.extend(b"[)>\x1e06\x1d")
            i += 1
        elif cw == 238:  # X12
            i += 1
            x12 = "\r*> 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            vals: list[int] = []
            while i < n and cws[i] != 254:
                v = (int(cws[i]) << 8) + (int(cws[i + 1]) if i + 1 < n else 0) - 1
                i += 2
                vals.extend(((v // 1600) % 40, (v // 40) % 40, v % 40))
            for v in vals:
                if v < len(x12):
                    out.append(ord(x12[v]))
            i += 1
        elif cw == 240:  # EDIFACT - 极少使用
            i += 1
            while i + 2 < n:
                c1, c2, c3 = cws[i], cws[i + 1], cws[i + 2]
                v = (c1 << 16) | (c2 << 8) | c3
                for shift in (18, 12, 6, 0):
                    c = (v >> shift) & 0x3F
                    if c == 31:
                        i += 3
                        break
                    out.append(c + 64 if c < 32 else c)
                else:
                    i += 3
                    continue
                break
        else:
            i += 1
    raw = bytes(out)
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("latin-1")


# ---------------------------------------------------------------------------
# 纠错与码字提取
# ---------------------------------------------------------------------------


def dm_decode_codewords(codewords: Sequence[int], size: int, erasures: Sequence[int] = ()) -> str:
    sym = DM_SYMBOLS.get(size)
    if sym is None:
        raise ValueError("unsupported Data Matrix size")
    _, _, _, _, data_cap, ecc_cap, blocks = sym
    cws = list(codewords)
    if len(cws) < data_cap + ecc_cap:
        raise ValueError("not enough codewords")
    cws = cws[:data_cap + ecc_cap]
    per_ecc = ecc_cap // blocks
    if blocks == 1:
        corrected, _ = _DM_RS.decode(cws, ecc_cap, erasures, first_root=1)
        return dm_decode_data(corrected[:data_cap])
    data_words = cws[:data_cap]
    ecc_words = cws[data_cap:]
    out_data = [0] * data_cap
    for b in range(blocks):
        idxs = list(range(b, data_cap, blocks))
        block_data = [data_words[k] for k in idxs]
        block_ecc = [ecc_words[k] for k in range(b, ecc_cap, blocks)]
        block_er = [i for i, k in enumerate(idxs) if k in set(erasures)]
        corrected, _ = _DM_RS.decode(block_data + block_ecc, per_ecc, block_er, first_root=1)
        for i, k in enumerate(idxs):
            out_data[k] = corrected[i]
    return dm_decode_data(out_data)


def dm_extract_codewords(sampled: list[list[int]], size: int) -> list[int]:
    sym = DM_SYMBOLS[size]
    _, region, reg_h, reg_v, data_cap, ecc_cap, _ = sym
    total_cw = data_cap + ecc_cap
    data_rows = reg_h * region
    data_cols = reg_v * region
    if reg_h == 1 and reg_v == 1:
        data = [row[1:size - 1] for row in sampled[1:size - 1]]
    else:
        data = []
        y = 1
        for ry in range(reg_h):
            rows = []
            for r in range(region):
                row_vals: list[int] = []
                x = 1
                for rx in range(reg_v):
                    row_vals.extend(sampled[y + r][x:x + region])
                    x += region + 1
                rows.append(row_vals)
            data.extend(rows)
            y += region + 1
    mapping = dm_build_placement_map(data_rows, data_cols, total_cw)
    vals = [0] * total_cw
    for r in range(data_rows):
        for c in range(data_cols):
            m = mapping[r][c]
            if m is None:
                continue
            pos, bit = m
            if data[r][c]:
                vals[pos] |= 1 << (7 - bit)
    return vals


# ---------------------------------------------------------------------------
# 图像检测与采样
# ---------------------------------------------------------------------------


def _otsu(gray: np.ndarray) -> float:
    hist = np.bincount(gray.astype(np.uint8).ravel(), minlength=256).astype(np.float64)
    total = hist.sum()
    if total <= 0:
        return 128.0
    sum_total = float(np.dot(np.arange(256), hist))
    wb = 0.0
    sb = 0.0
    best = -1.0
    bt = 127
    for t in range(256):
        wb += hist[t]
        if wb <= 0:
            continue
        wf = total - wb
        if wf <= 0:
            break
        sb += t * hist[t]
        var = wb * wf * (sb / wb - (sum_total - sb) / wf) ** 2
        if var > best:
            best = var
            bt = t
    return float(bt)


def _remove_border_components(mask: np.ndarray) -> np.ndarray:
    """去掉与图像边界连通的暗色大块（阴影暗角、横向折痕线等背景）。"""
    h, w = mask.shape
    if not mask.any():
        return mask
    ys, xs = np.nonzero(mask)
    # 用栈式 4 邻域泛洪标记所有边界连通前景；只对前景像素操作
    visited = np.zeros((h, w), dtype=bool)
    stack: list[tuple[int, int]] = []
    for x in range(w):
        if mask[0, x]:
            stack.append((0, x))
        if mask[h - 1, x]:
            stack.append((h - 1, x))
    for y in range(1, h - 1):
        if mask[y, 0]:
            stack.append((y, 0))
        if mask[y, w - 1]:
            stack.append((y, w - 1))
    while stack:
        y, x = stack.pop()
        if y < 0 or x < 0 or y >= h or x >= w or visited[y, x] or not mask[y, x]:
            continue
        visited[y, x] = True
        stack.append((y - 1, x)); stack.append((y + 1, x))
        stack.append((y, x - 1)); stack.append((y, x + 1))
    out = mask & ~visited
    if out.sum() < 64:
        return mask
    return out


def _binarize_variants(gray: np.ndarray):
    t = _otsu(gray)
    yield _remove_border_components(gray <= t)
    # 局部自适应（积分图），应对阴影梯度与反光
    f = gray.astype(np.float64)
    cs = np.pad(f, ((1, 0), (1, 0))).cumsum(0).cumsum(1)
    h, w = f.shape
    win = max(15, min(h, w) // 12) | 1
    half = win // 2
    ys = np.arange(h)
    xs = np.arange(w)
    y0 = np.maximum(0, ys - half)
    y1 = np.minimum(h, ys + half + 1)
    x0 = np.maximum(0, xs - half)
    x1 = np.minimum(w, xs + half + 1)
    s = cs[y1[:, None], x1[None, :]] - cs[y0[:, None], x1[None, :]] - cs[y1[:, None], x0[None, :]] + cs[y0[:, None], x0[None, :]]
    cnt = (y1 - y0)[:, None] * (x1 - x0)[None, :]
    local = s / np.maximum(1, cnt)
    yield _remove_border_components(f < local - 4.0)
    # 全局对比度增强后的 Otsu
    lo, hi = np.percentile(f, 2), np.percentile(f, 98)
    if hi - lo > 4:
        norm = np.clip((f - lo) / (hi - lo) * 255, 0, 255).astype(np.uint8)
        t2 = _otsu(norm)
        yield _remove_border_components(norm <= t2)
    # 纯暗前景阈值（针对强阴影渐变背景把背景压暗但条码仍接近纯黑的情况）
    med = float(np.median(f))
    mn = float(f.min())
    if med - mn > 40:
        t3 = mn + 0.30 * (med - mn)
        yield _remove_border_components(f <= t3)


def _min_area_angle(xs: np.ndarray, ys: np.ndarray) -> float:
    """返回使暗像素轴对齐包围盒面积最小的旋转角（度，0..90）。"""
    # 只取凸包近似：极值点可先用全部点；下采样避免大图慢
    if xs.size > 20000:
        step = max(1, xs.size // 20000)
        xs = xs[::step]
        ys = ys[::step]
    x = xs.astype(np.float64)
    y = ys.astype(np.float64)
    # 用细到粗搜索
    best_a = 0.0
    best_area = 1e30
    coarse = np.arange(0.0, 90.0, 1.0)
    for a in coarse:
        r = math.radians(a)
        c, s = math.cos(r), math.sin(r)
        px = x * c + y * s
        py = -x * s + y * c
        area = (px.max() - px.min()) * (py.max() - py.min())
        if area < best_area:
            best_area = area
            best_a = float(a)
    for a in np.arange(max(0.0, best_a - 1.5), min(90.0, best_a + 1.5), 0.15):
        r = math.radians(a)
        c, s = math.cos(r), math.sin(r)
        px = x * c + y * s
        py = -x * s + y * c
        area = (px.max() - px.min()) * (py.max() - py.min())
        if area < best_area:
            best_area = area
            best_a = float(a)
    return best_a


def _sample_homography(gray: np.ndarray, corners: np.ndarray, n: int) -> list[list[int]]:
    """corners: 4x2 图像坐标 (TL,TR,BR,BL)，采样 n x n 网格；灰度双线性 + Otsu。"""
    # 目标坐标 (u,v) 像素中心 -> 源坐标，求 3x3 单应
    src_pts = np.array([[0, 0], [n, 0], [n, n], [0, n]], dtype=np.float64)
    dst_pts = np.asarray(corners, dtype=np.float64)
    A = []
    b = []
    for (u, v), (x, y) in zip(src_pts, dst_pts):
        A.append([u, v, 1, 0, 0, 0, -u * x, -v * x])
        b.append(x)
        A.append([0, 0, 0, u, v, 1, -u * y, -v * y])
        b.append(y)
    try:
        h = np.linalg.solve(np.array(A, dtype=np.float64), np.array(b, dtype=np.float64))
    except np.linalg.LinAlgError:
        h = np.linalg.lstsq(np.array(A, dtype=np.float64), np.array(b, dtype=np.float64), rcond=None)[0]
    H = np.append(h, 1.0).reshape(3, 3)
    vals = np.zeros((n, n), dtype=np.float64)
    h_img, w_img = gray.shape
    for r in range(n):
        v = r + 0.5
        for c in range(n):
            u = c + 0.5
            p = H @ np.array([u, v, 1.0])
            if abs(p[2]) < 1e-9:
                vals[r, c] = 255
                continue
            x = p[0] / p[2]
            y = p[1] / p[2]
            if x < 0 or y < 0 or x >= w_img - 1 or y >= h_img - 1:
                vals[r, c] = 255
                continue
            x0 = int(x)
            y0 = int(y)
            fx = x - x0
            fy = y - y0
            v00 = float(gray[y0, x0])
            v10 = float(gray[y0, x0 + 1])
            v01 = float(gray[y0 + 1, x0])
            v11 = float(gray[y0 + 1, x0 + 1])
            vals[r, c] = (v00 * (1 - fx) + v10 * fx) * (1 - fy) + (v01 * (1 - fx) + v11 * fx) * fy
    # 局部相对阈值：二值化使用网格内 Otsu（平滑区域防反光影响）
    # 局部 3x3 自适应阈值：黑模块与局部白模块比较，抵抗阴影渐变/低对比
    vpad = np.pad(vals, 1, mode="edge")
    neigh = np.stack([vpad[dr:dr + n, dc:dc + n] for dr in range(3) for dc in range(3)], axis=0)
    lmin = neigh.min(axis=0)
    lmax = neigh.max(axis=0)
    thr = (lmin + lmax) * 0.5
    grid = []
    for r in range(n):
        row = []
        for c in range(n):
            v = vals[r, c]
            if lmax[r, c] - lmin[r, c] < 12:
                bit = 1 if v < 128 else 0
            else:
                bit = 1 if v <= thr[r, c] else 0
            row.append(bit)
        grid.append(row)
    return grid


def _border_score(mat: list[list[int]]) -> tuple[float, int]:
    """评估矩阵作为 Data Matrix 的边框匹配度，返回 (分数, 最佳旋转角度)。"""
    n = len(mat)
    best = (-1.0, 0)
    for rot in range(4):
        m = mat
        for _ in range(rot):
            m = [list(row) for row in zip(*m[::-1])]
        ok = 0
        total = 0
        # left col solid, bottom row solid
        for r in range(n):
            ok += 1 if m[r][0] == 1 else 0
            total += 1
        for c in range(n):
            ok += 1 if m[n - 1][c] == 1 else 0
            total += 1
        # top timing and right timing
        for c in range(n):
            exp = 1 if c % 2 == 0 else 0
            ok += 1 if m[0][c] == exp else 0
            total += 1
        for r in range(n):
            # 右上角属于顶部 timing 的最后一格（偶数尺寸下为白），右 timing 从下一行开始为黑
            exp = 1 if r % 2 == 1 else 0
            ok += 1 if m[r][n - 1] == exp else 0
            total += 1
        score = ok / total if total else 0.0
        if score > best[0]:
            best = (score, rot)
    return best


def _rotate_matrix(mat: list[list[int]], rot: int) -> list[list[int]]:
    m = mat
    for _ in range(rot % 4):
        m = [list(row) for row in zip(*m[::-1])]
    return m


def _border_connected_zero_cells(grid: list[list[int]], min_size: int = 8) -> set[tuple[int, int]]:
    """找出与矩阵边界连通、面积较大的全白连通块（白色遮挡/污损区域）。"""
    n = len(grid)
    seen: set[tuple[int, int]] = set()
    result: set[tuple[int, int]] = set()
    for r in range(n):
        for c in range(n):
            if grid[r][c] != 0 or (r, c) in seen:
                continue
            stack = [(r, c)]
            comp: list[tuple[int, int]] = []
            touches = False
            seen.add((r, c))
            while stack:
                y, x = stack.pop()
                comp.append((y, x))
                if y == 0 or x == 0 or y == n - 1 or x == n - 1:
                    touches = True
                for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    ny, nx = y + dy, x + dx
                    if 0 <= ny < n and 0 <= nx < n and grid[ny][nx] == 0 and (ny, nx) not in seen:
                        seen.add((ny, nx))
                        stack.append((ny, nx))
            if touches and len(comp) >= min_size:
                result.update(comp)
    return result


def _grid_cell_erasures(norm: list[list[int]], size: int, erased_cells: set[tuple[int, int]]) -> list[int]:
    sym = DM_SYMBOLS[size]
    _, region, reg_h, reg_v, data_cap, ecc_cap, _ = sym
    total_cw = data_cap + ecc_cap
    data_rows = reg_h * region
    data_cols = reg_v * region
    mapping = dm_build_placement_map(data_rows, data_cols, total_cw)
    # 建立采样矩阵行列 -> data 行列的映射（与 dm_extract_codewords 的裁剪规则一致）
    erasures: set[int] = set()
    if reg_h == 1 and reg_v == 1:
        for (r, c) in erased_cells:
            dr, dc = r - 1, c - 1
            if 0 <= dr < data_rows and 0 <= dc < data_cols:
                m = mapping[dr][dc]
                if m is not None:
                    erasures.add(m[0])
    else:
        row_map = []
        col_map = []
        y = 1
        for _ry in range(reg_h):
            for r in range(region):
                row_map.append(y + r)
            y += region + 1
        x = 1
        for _rx in range(reg_v):
            for c in range(region):
                col_map.append(x + c)
            x += region + 1
        inv_r = {v: i for i, v in enumerate(row_map)}
        inv_c = {v: i for i, v in enumerate(col_map)}
        for (r, c) in erased_cells:
            if r in inv_r and c in inv_c:
                m = mapping[inv_r[r]][inv_c[c]]
                if m is not None:
                    erasures.add(m[0])
    return sorted(erasures)


def _dense_white_patch_cells(norm: list[list[int]], expand: int) -> set[tuple[int, int]]:
    """检测矩阵内部/边缘的大块全白矩形遮挡核心并向外扩展到 patch 边界。"""
    import numpy as _np
    arr = _np.asarray(norm, dtype=_np.int8)
    z = (arr == 0)
    n = arr.shape[0]
    if n < 3 or not z.any():
        return set()
    pad = _np.pad(z, 1, mode="edge")
    cnt = sum(pad[dr:dr + n, dc:dc + n] for dr in range(3) for dc in range(3))
    core = z & (cnt >= 9)
    if int(core.sum()) < 4:
        return set()
    rr, cc = _np.nonzero(core)
    r0, r1 = max(0, int(rr.min()) - expand), min(n - 1, int(rr.max()) + expand)
    c0, c1 = max(0, int(cc.min()) - expand), min(n - 1, int(cc.max()) + expand)
    return {(r, c) for r in range(r0, r1 + 1) for c in range(c0, c1 + 1)}


def _try_decode_grid(mat: list[list[int]], size: int, try_mirrored: bool = True) -> Optional[tuple[str, int]]:
    score0, _ = _border_score(mat)
    for mirrored in ((False, True) if try_mirrored else (False,)):
        m = [row[::-1] for row in mat] if mirrored else mat
        # 尝试所有四向旋转（遮挡会破坏 L 边，最高分方向不一定是真实方向）
        for rot in range(4):
            norm = _rotate_matrix(m, rot)
            # 计算 canon 方向边框得分（直接评估规范方向）
            n = len(norm)
            ok = 0
            total = 0
            for r in range(n):
                ok += 1 if norm[r][0] == 1 else 0
                ok += 1 if norm[r][n - 1] == (1 if r % 2 == 1 else 0) else 0
                total += 2
            for c in range(n):
                ok += 1 if norm[0][c] == (1 if c % 2 == 0 else 0) else 0
                ok += 1 if norm[n - 1][c] == 1 else 0
                total += 2
            score = ok / total if total else 0.0
            if score < 0.82:
                continue
            try:
                cws = dm_extract_codewords(norm, size)
                text = dm_decode_codewords(cws, size)
                return text, rot + (4 if mirrored else 0)
            except Exception:
                pass
            # 白色污损遮挡：基于 3x3 密集全白核心的矩形区域做擦除
            ecc = DM_SYMBOLS[size][5]
            for expand in (0, 1, 2):
                cells = _dense_white_patch_cells(norm, expand)
                if not cells:
                    continue
                try:
                    era = _grid_cell_erasures(norm, size, cells)
                    if 0 < len(era) < ecc:
                        cws = dm_extract_codewords(norm, size)
                        text = dm_decode_codewords(cws, size, era)
                        return text, rot + (4 if mirrored else 0)
                except Exception:
                    pass
    return None

def _extract_corners(mask: np.ndarray) -> Optional[np.ndarray]:
    ys, xs = np.nonzero(mask)
    if xs.size < 100:
        return None
    # 先按最小面积角旋转
    angle = _min_area_angle(xs, ys)
    r = math.radians(angle)
    c, s = math.cos(r), math.sin(r)
    px = xs * c + ys * s
    py = -xs * s + ys * c
    minx, maxx = px.min(), px.max()
    miny, maxy = py.min(), py.max()
    # 旋转后四点 -> 逆变换回原图
    pts = []
    for rx, ry in ((minx, miny), (maxx, miny), (maxx, maxy), (minx, maxy)):
        x = rx * c - ry * s
        y = rx * s + ry * c
        pts.append((x, y))
    return np.array(pts, dtype=np.float64), angle


def _refine_corners_for_perspective(mask: np.ndarray, corners: np.ndarray, angle: float) -> np.ndarray:
    """用旋转后暗像素在四个方向的极值点修正透视梯形的角点。"""
    ys, xs = np.nonzero(mask)
    if xs.size == 0:
        return corners
    r = math.radians(angle)
    c, s = math.cos(r), math.sin(r)
    px = xs * c + ys * s
    py = -xs * s + ys * c
    # 在白角（右上缺失 1 个模块）情况下，极值点仍落在靠近角的边上；
    # 使用长边/短边延伸到交点会比单纯 bbox 略准。
    minx, maxx = px.min(), px.max()
    miny, maxy = py.min(), py.max()
    pts = np.array([[minx, miny], [maxx, miny], [maxx, maxy], [minx, maxy]], dtype=np.float64)
    out = []
    for rx, ry in pts:
        out.append((rx * c - ry * s, rx * s + ry * c))
    return np.array(out, dtype=np.float64)


def _rotate_gray(gray: np.ndarray, angle: float) -> tuple[np.ndarray, callable]:
    if abs(angle) < 0.05:
        return gray, None
    im = Image.fromarray(gray)
    # PIL rotate 逆时针；与 _min_area_angle 的坐标旋转方向一致需要顺时针旋转 -angle
    rot = np.asarray(im.rotate(angle, resample=Image.BILINEAR, expand=True, fillcolor=255), dtype=np.uint8)
    return rot, None


def _rank_simple_sizes(gray: np.ndarray, mask: np.ndarray):
    ys, xs = np.nonzero(mask)
    if xs.size < 64:
        return None, []
    bx0, bx1 = float(xs.min()), float(xs.max()) + 1.0
    by0, by1 = float(ys.min()), float(ys.max()) + 1.0
    bw, bh = bx1 - bx0, by1 - by0
    if min(bw, bh) < 24 or min(bw, bh) / max(bw, bh) < 0.55:
        return None, []
    bcx, bcy = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
    bmean = (bw + bh) / 2.0
    scored = []
    for size in DM_SYMBOLS:
        if size < 14 or size > 36:
            continue
        best = 0.0
        for cx in (bcx - 2.0, bcx, bcx + 2.0):
            for cy in (bcy - 2.0, bcy, bcy + 2.0):
                for ratio in (0.9, 0.95, 1.0):
                    w = bmean * ratio
                    quad = np.array([[cx - w / 2, cy - w / 2], [cx + w / 2, cy - w / 2],
                                     [cx + w / 2, cy + w / 2], [cx - w / 2, cy + w / 2]], dtype=float)
                    mat = _sample_homography(gray, quad, size)
                    sc, _ = _border_score(mat)
                    if sc > best:
                        best = sc
        scored.append((best, size))
    scored.sort(reverse=True)
    return (bcx, bcy, bmean), scored


def _decode_dm_wrinkle_fallback(gray: np.ndarray, mask: np.ndarray, try_mirrored: bool = True):
    """Data Matrix 褶皱兜底：搜索正弦位移场并配合 GF Reed-Solomon 解码。"""
    meta, scored = _rank_simple_sizes(gray, mask)
    if meta is None or not scored or scored[0][0] < 0.74:
        return None
    bcx, bcy, bmean = meta
    size_list = [sz for sc, sz in scored[:3] if sc >= 0.70]
    if not size_list:
        return None
    attempts = 0
    for size in size_list:
        for dcx in (-2.0, 0.0, 2.0, -4.0, 4.0):
            for dcy in (-2.0, 0.0, 2.0, -4.0, 4.0):
                for ratio in (0.93, 0.96, 0.9, 0.98, 0.86, 1.0):
                    width = bmean * ratio
                    module = width / size
                    period = 1.75 * width
                    cx, cy = bcx + dcx, bcy + dcy
                    u = (np.arange(size) + 0.5) / size
                    uu, vv = np.meshgrid(u, u)
                    xu = cx - width * 0.5 + uu * width
                    yu = cy - width * 0.5 + vv * width
                    fy0 = (yu - cy) / max(1.0, period)
                    fx0 = (xu - cx) / max(1.0, period)
                    for ar in (0.7, 0.35, 1.0):
                        for ayr in (0.7, 0.35, 1.0):
                            ax, ay = module * ar, module * ayr
                            for ip1 in range(8):
                                p1 = ip1 * math.pi / 4.0
                                for ip2 in range(0, 8, 2):
                                    p2 = ip2 * math.pi / 4.0
                                    attempts += 1
                                    if attempts > 1200:
                                        return None
                                    dx = ax * np.sin(2.0 * np.pi * fy0 + p1) + 0.35 * ax * np.sin(4.0 * np.pi * fy0)
                                    dy = ay * np.sin(2.0 * np.pi * fx0 + p2)
                                    vals = sample_bilinear(gray, xu - dx, yu - dy)
                                    th = _otsu(np.clip(np.round(vals), 0, 255).astype(np.uint8))
                                    bits = (vals < th).astype(np.int64).tolist()
                                    dec = _try_decode_grid(bits, size, try_mirrored=try_mirrored)
                                    if dec is not None:
                                        text, rotcode = dec
                                        return text, size, (cx - width / 2, cy - width / 2,
                                                            cx + width / 2, cy + width / 2), rotcode
    return None


def decode_datamatrix(gray_or_image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    gray = gray_or_image if isinstance(gray_or_image, np.ndarray) and gray_or_image.ndim == 2 \
        else load_gray(gray_or_image)
    opts = options or DecodeOptions()
    if not type_filter_allows(opts.enabled_types, "datamatrix"):
        return []
    results: list[BarcodeResult] = []
    seen: set[str] = set()
    for mask in _binarize_variants(gray):
        ys, xs = np.nonzero(mask)
        if xs.size < 64:
            continue
        info = _extract_corners(mask)
        if info is None:
            continue
        corners, angle = info
        rot_gray, _ = _rotate_gray(gray, angle)
        # 旋转后的暗像素 bbox 对应实际码区域，采样中心需对齐模块中心；
        # 这里直接在旋转图上重新取四角以避免旋转中心偏移误差。
        rot_mask_img = Image.fromarray((mask.astype(np.uint8) * 255)).rotate(
            angle, resample=Image.NEAREST, expand=True, fillcolor=0)
        rot_mask = np.asarray(rot_mask_img) > 127
        rys, rxs = np.nonzero(rot_mask)
        if rxs.size < 64:
            continue
        x0, x1 = float(rxs.min()), float(rxs.max()) + 1.0
        y0, y1 = float(rys.min()), float(rys.max()) + 1.0
        # 依照最小面积矩形映射回原旋转图坐标（_min_area_angle 的坐标系在 PIL 旋转后可能镜像平移，
        # 直接用旋转图 bbox 更稳妥）
        for size in (16, 18, 14, 20, 12, 22, 24, 10, 26, 32, 36):
            if size not in DM_SYMBOLS:
                continue
            # 轻微外扩/内缩补偿边框像素
            grid = None
            for pad in (0.0, 0.25, -0.25):
                xx0 = x0 - pad * (x1 - x0) / size
                xx1 = x1 + pad * (x1 - x0) / size
                yy0 = y0 - pad * (y1 - y0) / size
                yy1 = y1 + pad * (y1 - y0) / size
                corners_rot = np.array([[xx0, yy0], [xx1, yy0], [xx1, yy1], [xx0, yy1]], dtype=np.float64)
                g = _sample_homography(rot_gray, corners_rot, size)
                dec = _try_decode_grid(g, size, try_mirrored=opts.try_mirrored)
                if dec is not None:
                    text, rot_used = dec
                    if text and text not in seen:
                        seen.add(text)
                        results.append(BarcodeResult(
                            text=text,
                            symbology="DataMatrix",
                            raw_bytes=text.encode("utf-8"),
                            points=tuple((float(p[0]), float(p[1])) for p in corners),
                            extra={"size": size, "angle": angle},
                        ))
                    grid = g
                    break
            if grid is not None:
                break
        if results and not opts.multi:
            break
    if not results:
        # 褶皱/曲率等非常规几何兜底采样（正常路径未命中时才启动）
        for mask in list(_binarize_variants(gray))[:2]:
            fb = _decode_dm_wrinkle_fallback(gray, mask, try_mirrored=opts.try_mirrored)
            if fb is not None:
                text, size, box, rotcode = fb
                results.append(BarcodeResult(
                    text=text,
                    symbology="DataMatrix",
                    raw_bytes=text.encode("utf-8"),
                    points=((box[0], box[1]), (box[2], box[1]), (box[2], box[3]), (box[0], box[3])),
                    extra={"size": size, "angle": 0.0, "wrinkle": True, "orientation_code": rotcode},
                ))
                break
    return results[:1] if not opts.multi else results


__all__ = ["decode_datamatrix", "dm_decode_codewords", "dm_decode_data", "dm_extract_codewords"]