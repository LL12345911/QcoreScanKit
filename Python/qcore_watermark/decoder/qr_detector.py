"""QR 检测定位、网格采样与多码解码，对齐 iOS QCFinder/QCDetectorSampler 主链路。

实现链路：Otsu/自适应二值化 → 行/列 1:1:3:1:1 定位图案扫描 → 横纵交叉验证 →
定位三点分组 → 对齐图案搜索 → 单应透视采样 → QR 矩阵/位流解码。
为兼容反色、低对比、模糊、远距离小码和彩色通道反光，会按需尝试多组预处理与非破坏性回退。
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable, Optional, Sequence

import numpy as np
from PIL import Image

from .common import (
    BarcodeResult, DecodeOptions, binarize_adaptive, binarize_global, binarize_sauvola,
    fit_homography, load_gray, load_rgb, otsu_threshold, polygon_iou, project_points,
    sample_bilinear, type_filter_allows,
)
from .qr_decoder import QRDecodeResult, decode_qr_matrix


@dataclass
class FinderCandidate:
    x: float
    y: float
    module: float
    score: float = 0.0


@dataclass
class FinderTriple:
    tl: FinderCandidate
    tr: FinderCandidate
    bl: FinderCandidate
    indices: tuple[int, int, int]


def _ratio_ok(runs: Sequence[int], module: float) -> bool:
    tol = max(module * 0.75, 1.2)
    if abs(runs[0] - module) > tol or abs(runs[4] - module) > tol:
        return False
    if abs(runs[1] - module) > tol or abs(runs[3] - module) > tol:
        return False
    if abs(runs[2] - 3.0 * module) > 3.0 * tol:
        return False
    return True


def _extend_black_run(arr: np.ndarray, pos: int, step: int, limit: int,
                      max_gap: int) -> int:
    """从 pos 沿 step 方向扩展黑色游程，允许跨过不超过 max_gap 的细小白色噪点。"""
    idx = pos
    while True:
        while 0 <= idx + step < limit and bool(arr[idx + step]):
            idx += step
        j = idx
        gap = 0
        while 0 <= j + step < limit and not bool(arr[j + step]) and gap < max_gap:
            j += step
            gap += 1
        if gap > 0 and 0 <= j + step < limit and bool(arr[j + step]) and gap <= max_gap:
            idx = j + step
            continue
        return idx


def _cross_check(binary: np.ndarray, cx: float, cy: float,
                 err_module: float, transpose: bool = False) -> Optional[tuple[float, float, float]]:
    """在指定中心做水平+垂直 1:1:3:1:1 交叉验证，返回修正中心和模块尺寸。"""
    h, w = binary.shape
    module = max(err_module, 0.8)
    x = int(round(cx))
    y = int(round(cy))
    if x < 0 or x >= w or y < 0 or y >= h:
        return None
    for _ in range(2):
        # 水平方向：先找包含 (x,y) 的中心黑游程，再向两侧扩展 2 个黑游程
        if not binary[y, x]:
            # 在 errmodule 范围内寻找最近黑点，提升旋转/模糊中心偏移鲁棒性
            r = max(1, int(round(err_module * 0.75)))
            y0, y1 = max(0, y - r), min(h, y + r + 1)
            x0, x1 = max(0, x - r), min(w, x + r + 1)
            patch = binary[y0:y1, x0:x1]
            ys, xs = np.nonzero(patch)
            if len(xs) == 0:
                return None
            k = int(np.argmin((xs + x0 - x) ** 2 + (ys + y0 - y) ** 2))
            x, y = int(xs[k] + x0), int(ys[k] + y0)
            if not binary[y, x]:
                return None
        row = binary[y]
        gap_limit = max(1, int(module * 0.45))
        lx = _extend_black_run(row, x, -1, w, gap_limit)
        rx = _extend_black_run(row, x, 1, w, gap_limit)
        runs_h = [rx - lx + 1]
        p = lx - 1
        for want_black in (False, True):
            if p < 0 or bool(row[p]) != want_black:
                return None
            end = p
            while p >= 0 and bool(row[p]) == want_black:
                p -= 1
            runs_h.append(end - p)
        p = rx + 1
        for want_black in (False, True):
            if p >= w or bool(row[p]) != want_black:
                return None
            start = p
            while p < w and bool(row[p]) == want_black:
                p += 1
            runs_h.append(p - start)
        # runs_h 当前顺序：中心黑、左1白、左2黑、右1白、右2黑
        runs_h = [runs_h[2], runs_h[1], runs_h[0], runs_h[3], runs_h[4]]
        total_h = sum(runs_h)
        mh = total_h / 7.0
        if not _ratio_ok(runs_h, mh):
            return None
        new_x = lx - runs_h[0] - runs_h[1] + total_h / 2.0
        new_y = float(y)

        # 垂直方向
        col = binary[:, int(round(new_x))]
        yi = int(round(new_y))
        xi = int(round(new_x))
        if yi < 0 or yi >= h or not col[yi]:
            r = max(1, int(round(mh * 0.75)))
            y0, y1 = max(0, yi - r), min(h, yi + r + 1)
            x0, x1 = max(0, xi - r), min(w, xi + r + 1)
            patch = binary[y0:y1, x0:x1]
            ys, xs = np.nonzero(patch)
            if len(xs) == 0:
                return None
            k = int(np.argmin((xs + x0 - xi) ** 2 + (ys + y0 - yi) ** 2))
            xi, yi = int(xs[k] + x0), int(ys[k] + y0)
            if not binary[yi, xi]:
                return None
            col = binary[:, xi]
        vgap_limit = max(1, int(mh * 0.45))
        uy = _extend_black_run(col, yi, -1, h, vgap_limit)
        dy = _extend_black_run(col, yi, 1, h, vgap_limit)
        center = dy - uy + 1
        r_left = []
        p = uy - 1
        for want_black in (False, True):
            if p < 0 or bool(col[p]) != want_black:
                return None
            end = p
            while p >= 0 and bool(col[p]) == want_black:
                p -= 1
            r_left.append(end - p)
        r_right = []
        p = dy + 1
        for want_black in (False, True):
            if p >= h or bool(col[p]) != want_black:
                return None
            start = p
            while p < h and bool(col[p]) == want_black:
                p += 1
            r_right.append(p - start)
        runs_v = [r_left[1], r_left[0], center, r_right[0], r_right[1]]
        total_v = sum(runs_v)
        mv = total_v / 7.0
        if not _ratio_ok(runs_v, mv):
            return None
        new_y = uy - runs_v[0] - runs_v[1] + total_v / 2.0
        module = (mh + mv) * 0.5
        if abs(module - err_module) > max(err_module * 0.8, 1.5):
            return None
        x, y = int(round(new_x)), int(round(new_y))
        if x < 0 or x >= w or y < 0 or y >= h:
            return None
        cx, cy = new_x, new_y
    if transpose:
        return cy, cx, module
    return cx, cy, module


def _row_candidates(binary: np.ndarray, row_start: int, row_end: int,
                    row_indices: Iterable[int]) -> list[FinderCandidate]:
    h, w = binary.shape
    found: list[FinderCandidate] = []
    for y in row_indices:
        if y < row_start or y >= row_end:
            continue
        row = binary[y]
        changes = np.flatnonzero(row[1:] != row[:-1]) + 1
        if len(changes) < 4:
            continue
        starts = np.concatenate(([0], changes))
        ends = np.concatenate((changes, [w]))
        lengths = (ends - starts).astype(np.int32)
        colors = row[starts]
        n = len(lengths)
        if n < 5:
            continue
        # 向量化筛选 5 元游程窗口，仅对通过比例检查的窗口做交叉验证，避免噪声图逐窗口 Python 循环
        win = np.lib.stride_tricks.sliding_window_view(lengths, 5)
        total = win.sum(axis=1).astype(np.float64)
        module = total / 7.0
        tol = np.maximum(module * 0.55, 0.5)
        cond = (colors[:n - 4] &
                (total >= 9) &
                (module >= 1.0) &
                (np.abs(win[:, 0] - module) <= tol) &
                (np.abs(win[:, 1] - module) <= tol) &
                (np.abs(win[:, 2] - 3.0 * module) <= module * 1.5 + 0.5) &
                (np.abs(win[:, 3] - module) <= tol) &
                (np.abs(win[:, 4] - module) <= tol))
        matches = np.flatnonzero(cond)
        if len(matches) > 8:
            # 每行按 1:1:3:1:1 误差排序，仅交叉验证最像的若干窗口（噪声行通常命中大量伪窗口）
            err = (np.abs(win[matches, 0] - module[matches])
                   + np.abs(win[matches, 1] - module[matches])
                   + np.abs(win[matches, 2] - 3.0 * module[matches])
                   + np.abs(win[matches, 3] - module[matches])
                   + np.abs(win[matches, 4] - module[matches])) / total[matches]
            order = np.argsort(err)[:8]
            matches = matches[order[np.argsort(matches[order])]]
        for i in matches:
            l = win[i]
            m = float(module[i])
            cx = float(starts[i]) + float(l[0] + l[1]) + float(l[2]) * 0.5
            cc = _cross_check(binary, cx, float(y), m)
            if cc is not None:
                found.append(FinderCandidate(cc[0], cc[1], cc[2]))
    return found


def _find_finder_candidates(binary: np.ndarray, effort: str = "balanced") -> list[FinderCandidate]:
    h, w = binary.shape
    min_dim = min(h, w)
    stride = 1
    if effort == "fast":
        stride = 2 if min_dim >= 600 else 1
    elif effort != "deep" and (h * w >= 700000 or min_dim >= 1400):
        stride = 2
    rows = range(0, h, stride)
    cands = _row_candidates(binary, 0, h, rows)
    # 列扫描：补充旋转/窄条码，映射回原图坐标
    t = np.ascontiguousarray(binary.T)
    cols = range(0, w, stride)
    tcands = _row_candidates(t, 0, w, cols)
    for c in tcands:
        # _row_candidates 在转置坐标中的 (cx,cy) -> 原图 (x=cy, y=cx)
        cands.append(FinderCandidate(c.y, c.x, c.module))

    # 合并邻近候选
    merged: list[FinderCandidate] = []
    for c in cands:
        hit = False
        for i, m in enumerate(merged):
            d = math.hypot(c.x - m.x, c.y - m.y)
            if d <= max(m.module * 1.2, c.module * 1.2, 1.5):
                w1 = max(1.0, m.module)
                w2 = max(1.0, c.module)
                merged[i] = FinderCandidate(
                    (m.x * w1 + c.x * w2) / (w1 + w2),
                    (m.y * w1 + c.y * w2) / (w1 + w2),
                    (m.module + c.module) * 0.5,
                    m.score + 1.0)
                hit = True
                break
        if not hit:
            merged.append(FinderCandidate(c.x, c.y, c.module, 1.0))
    # 过滤低支持度噪声候选：真实定位图案会在多行/多列反复命中，分数显著高于噪声。
    if merged:
        max_score = max(c.score for c in merged)
        threshold = max(2.0, max_score * 0.45)
        strong = [c for c in merged if c.score >= threshold]
        if len(strong) >= 3:
            merged = strong
        merged.sort(key=lambda c: c.score, reverse=True)
        merged = merged[:16]
    return merged


def _triple_geometry(a: FinderCandidate, b: FinderCandidate, c: FinderCandidate):
    pts = [a, b, c]
    dists = {
        (0, 1): math.hypot(a.x - b.x, a.y - b.y),
        (0, 2): math.hypot(a.x - c.x, a.y - c.y),
        (1, 2): math.hypot(b.x - c.x, b.y - c.y),
    }
    longest_pair = max(dists, key=dists.get)
    right_idx = next(i for i in (0, 1, 2) if i not in longest_pair)
    i, j = longest_pair
    tl = pts[right_idx]
    tr, bl = pts[i], pts[j]
    d1 = math.hypot(tr.x - tl.x, tr.y - tl.y)
    d2 = math.hypot(bl.x - tl.x, bl.y - tl.y)
    if d1 < 3 or d2 < 3:
        return None
    # 直角检验
    v1 = (tr.x - tl.x, tr.y - tl.y)
    v2 = (bl.x - tl.x, bl.y - tl.y)
    cosang = abs(v1[0] * v2[0] + v1[1] * v2[1]) / (d1 * d2)
    if cosang > 0.32:
        return None
    if not (0.55 <= d1 / d2 <= 1.8):
        return None
    mods = (tl.module, tr.module, bl.module)
    if max(mods) / max(1e-6, min(mods)) > 2.6:
        return None
    return right_idx, i, j, d1, d2


_ALIGN_TPL = (
    (1, 1, 1, 1, 1),
    (1, 0, 0, 0, 1),
    (1, 0, 1, 0, 1),
    (1, 0, 0, 0, 1),
    (1, 1, 1, 1, 1),
)


def _alignment_candidates(binary: np.ndarray, px: float, py: float,
                          module: float, radius_factor: float = 9.0,
                          ex: Optional[tuple[float, float]] = None,
                          ey: Optional[tuple[float, float]] = None) -> list[tuple[float, float]]:
    """在预测位置附近搜索 5x5 对齐图案中心，返回按匹配度/距离排序的候选。

    对齐图案横纵截面均为 黑-白-黑-白-黑（中心为约 1 模块黑块，两侧白环与黑框各 1 模块）。
    强透视或弯曲时预测位置偏差可达数个模块，故使用较宽搜索半径并做 5x5 模板复核。
    """
    h, w = binary.shape
    rad = max(4, int(round(module * radius_factor)))
    # 额外留出 3 模块边距，避免窗口边界截断 5x5 对齐图案的外圈黑环
    pad = int(math.ceil(module * 3.0)) + 2
    x0, x1 = max(0, int(round(px)) - rad - pad), min(w, int(round(px)) + rad + pad + 1)
    y0, y1 = max(0, int(round(py)) - rad - pad), min(h, int(round(py)) + rad + pad + 1)
    if x1 - x0 < 5 or y1 - y0 < 5:
        return []
    cands: dict[tuple[int, int], tuple[float, float, float]] = {}
    # 允许局部模块尺寸因透视/畸变相对定位模块有偏差；外圈黑环可能粘连相邻数据黑块，故不设上限
    lo, hi = 0.30 * module, 1.95 * module
    lo_outer = 0.25 * module
    y_step = max(1, int(module * 0.35)) if module > 4.0 else 1
    for y in range(y0, y1, y_step):
        row = binary[y, x0:x1]
        if row.size < 5:
            continue
        changes = np.flatnonzero(row[1:] != row[:-1]) + 1
        starts = np.concatenate(([0], changes))
        ends = np.concatenate((changes, [len(row)]))
        lens = ends - starts
        colors = row[starts]
        n = len(lens)
        for k in range(2, n - 2):
            if not colors[k]:
                continue
            if not (colors[k - 2] and not colors[k - 1] and not colors[k + 1] and colors[k + 2]):
                continue
            if not all(lo <= lens[j] <= hi for j in (k - 1, k, k + 1)):
                continue
            if lens[k - 2] < lo_outer or lens[k + 2] < lo_outer:
                continue
            cx = x0 + starts[k] + lens[k] * 0.5
            xi = int(round(cx))
            if xi < 0 or xi >= w or not binary[y, xi]:
                continue
            col = binary[:, xi]
            # 纵向扩展中心黑块
            uy = y
            while uy > 0 and col[uy - 1]:
                uy -= 1
            dy = y
            while dy + 1 < h and col[dy + 1]:
                dy += 1
            center_len = dy - uy + 1
            if not (lo <= center_len <= hi):
                continue
            # 向上/向下获取 白-黑 两段
            runs_up = []
            p = uy - 1
            ok = True
            for want_black in (False, True):
                if p < 0 or bool(col[p]) != want_black:
                    ok = False
                    break
                end = p
                while p >= 0 and bool(col[p]) == want_black:
                    p -= 1
                seg = end - p
                if want_black:
                    if seg < lo_outer:
                        ok = False
                        break
                elif not (lo <= seg <= hi):
                    ok = False
                    break
                runs_up.append(seg)
            if not ok:
                continue
            runs_dn = []
            p = dy + 1
            for want_black in (False, True):
                if p >= h or bool(col[p]) != want_black:
                    ok = False
                    break
                st = p
                while p < h and bool(col[p]) == want_black:
                    p += 1
                seg = p - st
                if want_black:
                    if seg < lo_outer:
                        ok = False
                        break
                elif not (lo <= seg <= hi):
                    ok = False
                    break
                runs_dn.append(seg)
            if not ok:
                continue
            cy = (uy + dy) * 0.5
            local_m = (center_len + 2.0 * runs_up[0] + 2.0 * runs_dn[0]) / 5.0
            # 5x5 模板复核：优先按定位图案推导的局部旋转轴采样
            key = (int(round(cx / 2.0)), int(round(cy / 2.0)))
            if key in cands:
                continue
            match = 0
            total = 0
            m = local_m
            if ex is not None and ey is not None:
                el = math.hypot(ex[0], ex[1]) or 1.0
                eu = math.hypot(ey[0], ey[1]) or 1.0
                ux, uy = ex[0] / el, ex[1] / el
                vx, vy = ey[0] / eu, ey[1] / eu
            else:
                ux, uy, vx, vy = 1.0, 0.0, 0.0, 1.0
            for r in range(-2, 3):
                for c in range(-2, 3):
                    sx = int(round(cx + (c * ux + r * vx) * m))
                    sy = int(round(cy + (c * uy + r * vy) * m))
                    if 0 <= sx < w and 0 <= sy < h:
                        val = 1 if binary[sy, sx] else 0
                    else:
                        val = 0
                    match += 1 if val == _ALIGN_TPL[r + 2][c + 2] else 0
                    total += 1
            score = match / max(1, total)
            if score >= 0.72:
                dist = (cx - px) ** 2 + (cy - py) ** 2
                cands[key] = (cx, cy, score - math.sqrt(dist) / max(module * 20.0, 1.0))
    ordered = sorted(cands.values(), key=lambda item: item[2], reverse=True)
    return [(item[0], item[1]) for item in ordered[:8]]


def _alignment_search(binary: np.ndarray, px: float, py: float,
                      module: float) -> Optional[tuple[float, float]]:
    cands = _alignment_candidates(binary, px, py, module)
    return cands[0] if cands else None


def _sample_matrix(gray: np.ndarray, binary: np.ndarray, dim: int,
                   h_mat: np.ndarray) -> tuple[list[list[bool]], list[list[int]]]:
    g = np.arange(dim, dtype=np.float64) + 0.5
    rr, cc = np.meshgrid(g, g, indexing="ij")
    pts = np.stack([cc.ravel(), rr.ravel()], axis=1)
    mapped = project_points(h_mat, pts)
    xs = mapped[:, 0]
    ys = mapped[:, 1]
    vals = sample_bilinear(gray, xs, ys)
    # 用采样区域自身的 Otsu 阈值，避免原图局部光照偏差
    gv = np.clip(vals, 0, 255).astype(np.uint8).reshape(dim, dim)
    t = otsu_threshold(gv)
    # 与 binarize_global 保持一致：灰度 <= 阈值判为黑
    mat = (gv <= t)
    # 置信度：局部采样值与阈值的间隔 + 周边 3×3 区域对比度。
    # 反光/白色遮挡造成的大片饱和均匀区域虽然离阈值很远，但局部几乎没有明暗交替，
    # 必须降低置信度，供 RS 软擦除优先擦除。
    margin = np.abs(gv.astype(np.float64) - t) / 128.0
    fv = gv.astype(np.float64)
    pad = np.pad(fv, 1, mode="edge")
    neighbors = [pad[dr:dr + dim, dc:dc + dim] for dr in range(3) for dc in range(3)]
    stack = np.stack(neighbors, axis=0)
    local_range = stack.max(axis=0) - stack.min(axis=0)
    contrast = np.clip((local_range - 16.0) / 120.0, 0.0, 1.0)
    conf = np.clip(np.minimum(margin, contrast) * 255.0, 0, 255).astype(np.int32)
    # 强反光：正常白底与高光饱和区存在明显亮度阶差时，将高光模块标记为负置信度，
    # 供 RS 分组擦除优先定位被反光洗白的码字（不改变二值矩阵本身）
    bright = fv[fv > 180.0]
    if bright.size:
        white_med = float(np.median(bright))
        hi_val = float(fv.max())
        if hi_val >= white_med + 3.0:
            glare_cut = white_med + 3.0
            conf[fv >= glare_cut] = -1
    return mat.tolist(), conf.tolist()


def _sample_matrix_binary(binary: np.ndarray, dim: int, h_mat: np.ndarray) -> list[list[bool]]:
    g = np.arange(dim, dtype=np.float64) + 0.5
    rr, cc = np.meshgrid(g, g, indexing="ij")
    pts = np.stack([cc.ravel(), rr.ravel()], axis=1)
    mapped = project_points(h_mat, pts)
    xs = np.clip(np.round(mapped[:, 0]).astype(np.int32), 0, binary.shape[1] - 1)
    ys = np.clip(np.round(mapped[:, 1]).astype(np.int32), 0, binary.shape[0] - 1)
    bits = binary[ys, xs].reshape(dim, dim)
    return bits.tolist()


_FINDER_7 = (
    (1, 1, 1, 1, 1, 1, 1),
    (1, 0, 0, 0, 0, 0, 1),
    (1, 0, 1, 1, 1, 0, 1),
    (1, 0, 1, 1, 1, 0, 1),
    (1, 0, 1, 1, 1, 0, 1),
    (1, 0, 0, 0, 0, 0, 1),
    (1, 1, 1, 1, 1, 1, 1),
)


def _finder_consistency(mat: Sequence[Sequence[bool]], dim: int) -> float:
    """采样网格三个角的 7×7 定位图案一致率，用于快速排除错误朝向/错误尺寸伪网格。"""
    if dim < 21:
        return 0.0
    match = 0
    total = 0
    for oy, ox in ((0, 0), (0, dim - 7), (dim - 7, 0)):
        for r in range(7):
            row = mat[oy + r]
            exp_row = _FINDER_7[r]
            for c in range(7):
                if bool(row[ox + c]) == bool(exp_row[c]):
                    match += 1
                total += 1
    return match / total


def _quick_finder_consistency(binary: np.ndarray, dim: int, h_mat: np.ndarray) -> float:
    """仅采样三个 7×7 定位图案区域，快速排除错误三连组/朝向/尺寸。"""
    # 角点偏移用 dim 动态处理：原点角 (0,0)/(0,dim-7)/(dim-7,0)
    match = 0
    total = 0
    for oy, ox in ((0.0, 0.0), (0.0, dim - 7.0), (dim - 7.0, 0.0)):
        rs = np.arange(7, dtype=np.float64) + 0.5 + oy
        cs = np.arange(7, dtype=np.float64) + 0.5 + ox
        rr, cc = np.meshgrid(rs, cs, indexing="ij")
        pts = np.stack([cc.ravel(), rr.ravel()], axis=1)
        mapped = project_points(h_mat, pts)
        xs = np.clip(np.round(mapped[:, 0]).astype(np.int32), 0, binary.shape[1] - 1)
        ys = np.clip(np.round(mapped[:, 1]).astype(np.int32), 0, binary.shape[0] - 1)
        vals = binary[ys, xs].reshape(7, 7)
        for r in range(7):
            for c in range(7):
                if bool(vals[r, c]) == bool(_FINDER_7[r][c]):
                    match += 1
                total += 1
    return match / max(1, total)


_SMALL_CROP_CACHE: dict = {}


def _decode_small_module_crop(gray: np.ndarray, tl: FinderCandidate, tr: FinderCandidate,
                              bl: FinderCandidate, effort: str, try_mirrored: bool = True) -> Optional[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]]:
    """远距离小模块（<2.6px）先在局部裁剪区域上采样后重新定位解码，避免采样相位误差。"""
    module = (tl.module + tr.module + bl.module) / 3.0
    if module <= 0 or module >= 2.6 or effort == "fast":
        return None
    h, w = gray.shape
    span = max(math.hypot(tr.x - tl.x, tr.y - tl.y), math.hypot(bl.x - tl.x, bl.y - tl.y))
    pad = int(max(20, span * 1.25))
    x0 = max(0, int(math.floor(min(tl.x, tr.x, bl.x) - pad)))
    x1 = min(w, int(math.ceil(max(tl.x, tr.x, bl.x) + pad)))
    y0 = max(0, int(math.floor(min(tl.y, tr.y, bl.y) - pad)))
    y1 = min(h, int(math.ceil(max(tl.y, tr.y, bl.y) + pad)))
    if x1 - x0 < 16 or y1 - y0 < 16:
        return None
    crop = gray[y0:y1, x0:x1]
    fac = max(2.5, min(6.0, 7.0 / max(module, 0.7)))
    # 控制上采样面积，避免极端大裁剪占用过多内存
    max_pixels = 3_000_000
    while (crop.shape[1] * fac) * (crop.shape[0] * fac) > max_pixels and fac > 1.8:
        fac *= 0.8
    up_w = max(1, int(round(crop.shape[1] * fac)))
    up_h = max(1, int(round(crop.shape[0] * fac)))
    up = np.asarray(Image.fromarray(crop).resize((up_w, up_h), Image.Resampling.BILINEAR), dtype=np.uint8)
    variants = [binarize_global(up), binarize_adaptive(up), binarize_sauvola(up)]
    for b in variants:
        cands = _find_finder_candidates(b, effort)
        if len(cands) < 3:
            continue
        out = _group_and_decode(up, b, cands, "balanced", False, None, try_mirrored=try_mirrored)
        if out:
            res, pts = out[0]
            mapped = tuple((px / fac + x0, py / fac + y0) for px, py in pts)
            return res, mapped
    return None


def _try_decode_quad(gray: np.ndarray, binary: np.ndarray,
                     tl: FinderCandidate, tr: FinderCandidate, bl: FinderCandidate,
                     effort: str, try_mirrored: bool = True) -> Optional[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]]:
    d1 = math.hypot(tr.x - tl.x, tr.y - tl.y)
    d2 = math.hypot(bl.x - tl.x, bl.y - tl.y)
    module = (tl.module + tr.module + bl.module) / 3.0
    if module <= 0:
        return None
    # 图像坐标系（y 向下）中正向 QR 的 TL→TR→BL 叉积为正；
    # 仅保留保向三定位点标注，镜像图会得到镜像矩阵并交由 try_mirrored 决定是否解码。
    cross = (tr.x - tl.x) * (bl.y - tl.y) - (tr.y - tl.y) * (bl.x - tl.x)
    if cross <= 0.0:
        return None
    raw_dim = (d1 + d2) / (2.0 * module) + 7.0
    if raw_dim < 18 or raw_dim > 180:
        return None
    base_dim = int(round(raw_dim))
    # 对齐到 4k+1，并尝试邻近尺寸以容忍透视/模块尺寸估计误差
    base_dim = 17 + 4 * max(1, int(round((base_dim - 17) / 4.0)))
    dims = [base_dim, base_dim - 4, base_dim + 4] if effort != "fast" else [base_dim]
    dims = [d for d in dims if 21 <= d <= 177 and (d - 17) % 4 == 0]
    if not dims:
        return None
    if module < 2.6 and effort != "fast":
        # 仅对几何尺寸自洽且三个定位点置信度足够的紧凑小码触发裁剪上采样，
        # 避免噪声伪三连组放大整图
        span = max(d1, d2)
        min_score = min(tl.score, tr.score, bl.score)
        if min_score >= 5.0 and span <= min(gray.shape[:2]) * 0.45 and base_dim <= 73:
            key = (gray.shape, tuple(sorted(((round(tl.x, 1), round(tl.y, 1)),
                                             (round(tr.x, 1), round(tr.y, 1)),
                                             (round(bl.x, 1), round(bl.y, 1))))))
            if key not in _SMALL_CROP_CACHE:
                _SMALL_CROP_CACHE[key] = _decode_small_module_crop(gray, tl, tr, bl, effort, try_mirrored=try_mirrored)
            if _SMALL_CROP_CACHE[key] is not None:
                return _SMALL_CROP_CACHE[key]
    # 变换前快速检查四点方向合理性
    for dim in dims:
        if not (0.3 * dim * module <= min(d1, d2) <= 1.1 * dim * module):
            continue
        brx = tr.x + bl.x - tl.x
        bry = tr.y + bl.y - tl.y
        src_quad = [(3.5, 3.5), (dim - 3.5, 3.5), (3.5, dim - 3.5), (dim - 3.5, dim - 3.5)]
        dst_quad = [(tl.x, tl.y), (tr.x, tr.y), (bl.x, bl.y), (brx, bry)]
        h0 = fit_homography(src_quad, dst_quad)
        if h0 is None:
            continue
        # 先用 147 个定位点采样快速过滤，避免无效三连组做整矩阵采样与 RS 解码；
        # 强透视下三定位点平行四边形近似会明显偏斜，此时改用对齐图案候选来放行
        quick_score = _quick_finder_consistency(binary, dim, h0)
        quick_ok = quick_score >= 0.72
        # 圆形/星形码点和菱形码眼的艺术二维码定位一致性会低于标准 7x7 模板，
        # 但格式位与 RS 校验仍然可靠，因此允许在合理下限上直接尝试一次宽松解码。
        relaxed_ok = quick_score >= 0.38
        align_pts: list[Optional[tuple[float, float]]] = [None]
        min_cand_score = min(tl.score, tr.score, bl.score)
        if dim >= 25 and min_cand_score >= 5.0 and (quick_ok or quick_score >= 0.32):
            frac = (dim - 10.0) / (dim - 7.0)
            px = tl.x + frac * ((tr.x - tl.x) + (bl.x - tl.x))
            py = tl.y + frac * ((tr.y - tl.y) + (bl.y - tl.y))
            ex_axis = ((tr.x - tl.x) / max(1.0, dim - 7.0), (tr.y - tl.y) / max(1.0, dim - 7.0))
            ey_axis = ((bl.x - tl.x) / max(1.0, dim - 7.0), (bl.y - tl.y) / max(1.0, dim - 7.0))
            acands = _alignment_candidates(binary, px, py, module, ex=ex_axis, ey=ey_axis)
            if acands:
                align_pts = list(acands[:5])
        if not quick_ok and not relaxed_ok and len(align_pts) <= 1:
            continue
        for align_pt in align_pts:
            # 4 点单应（找到对齐图案时使用 4 点透视，否则退回 3 点平行四边形近似）
            if align_pt is not None:
                src4 = [(3.5, 3.5), (dim - 3.5, 3.5), (3.5, dim - 3.5), (dim - 6.5, dim - 6.5)]
                dst4 = [(tl.x, tl.y), (tr.x, tr.y), (bl.x, bl.y), align_pt]
            else:
                src4 = src_quad
                dst4 = dst_quad
            h_mat = fit_homography(src4, dst4)
            if h_mat is None:
                continue
            # 先二值采样（保留自适应阈值效果），失败再用灰度局部阈值；
            # 最终结果始终由格式位/版本信息与 Reed-Solomon 强校验决定。
            mat = _sample_matrix_binary(binary, dim, h_mat)
            res = None
            fc = _finder_consistency(mat, dim)
            if fc >= 0.68 or relaxed_ok or fc >= 0.40:
                try:
                    res = decode_qr_matrix(mat, max_format_dist=2, try_mirrored=try_mirrored)
                except Exception:
                    res = None
            if res is None:
                gmat, gconf = _sample_matrix(gray, binary, dim, h_mat)
                gfc = _finder_consistency(gmat, dim)
                if gfc >= 0.56 or relaxed_ok or gfc >= 0.36:
                    try:
                        res = decode_qr_matrix(gmat, gconf, max_format_dist=2,
                                               try_mirrored=try_mirrored)
                    except Exception:
                        res = None
            if res is None:
                continue
            # 外接四边形（估算数据区四角）
            corners = project_points(h_mat, np.array([[0.0, 0.0], [dim, 0.0], [dim, dim], [0.0, dim]]))
            pts = tuple((float(p[0]), float(p[1])) for p in corners)
            return res, pts
    return None


def _group_and_decode(gray: np.ndarray, binary: np.ndarray, cands: list[FinderCandidate],
                      effort: str, multi: bool,
                      seen: Optional[list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]]] = None,
                      try_mirrored: bool = True
                      ) -> list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]]:
    if len(cands) < 3:
        return []
    results: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]] = []
    used: set[int] = set()
    n = len(cands)
    triples: list[tuple[float, int, int, int, tuple]] = []
    for i in range(n):
        for j in range(i + 1, n):
            for k in range(j + 1, n):
                geom = _triple_geometry(cands[i], cands[j], cands[k])
                if geom is None:
                    continue
                right, a, b, d1, d2 = geom
                pts_idx = (i, j, k)
                tl_i = pts_idx[right]
                tr_i, bl_i = pts_idx[a], pts_idx[b]
                # 优先高置信定位点、直角规整、两直角边接近的组合
                score_rank = -(cands[i].score + cands[j].score + cands[k].score)
                score_rank += (abs(d1 - d2) / max(d1, d2)) * 20.0
                triples.append((score_rank, i, j, k, (tl_i, tr_i, bl_i)))
    triples.sort(key=lambda t: t[0])
    max_triples = 300 if effort != "deep" else 600
    triples = triples[:max_triples]
    for _, i, j, k, (tl_i, tr_i, bl_i) in triples:
        if multi and len({i, j, k} & used) > 0:
            continue
        known_boxes = list(seen) if seen else []
        if results:
            known_boxes = known_boxes + results
        if known_boxes:
            cx = (cands[tl_i].x + cands[tr_i].x + cands[bl_i].x) / 3.0
            cy = (cands[tl_i].y + cands[tr_i].y + cands[bl_i].y) / 3.0
            covered = False
            for _, old_pts in known_boxes:
                xs = [p[0] for p in old_pts]
                ys = [p[1] for p in old_pts]
                if min(xs) <= cx <= max(xs) and min(ys) <= cy <= max(ys):
                    covered = True
                    break
            if covered:
                continue
        if not multi and results:
            break
        # 同一三角形尝试 3 种循环标注 × 2 种手性，覆盖 0/90/180/270° 旋转与镜像
        variants = []
        base = (tl_i, tr_i, bl_i)
        for cyc in range(3):
            a0, a1, a2 = base[cyc], base[(cyc + 1) % 3], base[(cyc + 2) % 3]
            variants.append((a0, a1, a2))
            variants.append((a0, a2, a1))
        for a0, a1, a2 in variants:
            ctl, ctr, cbl = cands[a0], cands[a1], cands[a2]
            # 角度与边长合理性
            d1 = math.hypot(ctr.x - ctl.x, ctr.y - ctl.y)
            d2 = math.hypot(cbl.x - ctl.x, cbl.y - ctl.y)
            if d1 < 3 or d2 < 3 or not (0.5 <= d1 / d2 <= 2.0):
                continue
            out = _try_decode_quad(gray, binary, ctl, ctr, cbl, effort, try_mirrored=try_mirrored)
            if out is not None:
                res, pts = out
                # 去重
                dup = False
                for old_res, old_pts in results:
                    if old_res.text == res.text and polygon_iou(pts, old_pts) > 0.5:
                        dup = True
                        break
                if not dup:
                    results.append((res, pts))
                    used.update((i, j, k))
                break
        if not multi and results:
            break
        if multi and len(results) >= 12:
            break
    return results


def _upscale_gray(gray: np.ndarray, factor: float) -> np.ndarray:
    if factor <= 1.0:
        return gray
    im = Image.fromarray(gray).resize(
        (max(1, int(round(gray.shape[1] * factor))), max(1, int(round(gray.shape[0] * factor)))),
        Image.Resampling.BILINEAR)
    return np.asarray(im, dtype=np.uint8)


def _recover_two_finder(gray: np.ndarray, binary: np.ndarray,
                        cands: list[FinderCandidate], effort: str,
                        seen: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]],
                        try_mirrored: bool = True
                        ) -> list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]]:
    """强反光/遮挡导致一个定位图案缺失时，用两个对角定位点重建正方形其余两角并解码。"""
    if len(cands) < 2:
        return []
    top_score = max(c.score for c in cands)
    strong = [c for c in cands if c.score >= max(1.0, top_score * 0.4)][:3]
    if len(strong) < 2:
        return []
    out: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]] = []
    for i in range(len(strong)):
        for j in range(i + 1, len(strong)):
            a, b = strong[i], strong[j]
            mod = (a.module + b.module) / 2.0
            if mod < 2.5:
                continue
            if max(a.module, b.module) / max(1e-6, min(a.module, b.module)) > 1.6:
                continue
            diag = math.hypot(b.x - a.x, b.y - a.y)
            ratio = diag / mod
            if ratio < 18.0 or ratio > 260.0:
                continue
            raw_dim = diag / (math.sqrt(2.0) * mod) + 7.0
            nearest = 17 + 4 * max(1, int(round((raw_dim - 17.0) / 4.0)))
            if nearest < 21 or nearest > 73 or abs(raw_dim - nearest) > 1.2:
                continue
            ox, oy = (a.x + b.x) / 2.0, (a.y + b.y) / 2.0
            wx, wy = -(b.y - a.y) / 2.0, (b.x - a.x) / 2.0
            bpt = (ox + wx, oy + wy)
            dpt = (ox - wx, oy - wy)
            corners = [(a.x, a.y), bpt, (b.x, b.y), dpt]
            for tl_i in range(4):
                for step in (1, -1):
                    tr_i = (tl_i + step) % 4
                    bl_i = (tl_i - step) % 4
                    tl = FinderCandidate(corners[tl_i][0], corners[tl_i][1], mod, a.score)
                    tr = FinderCandidate(corners[tr_i][0], corners[tr_i][1], mod, a.score)
                    bl = FinderCandidate(corners[bl_i][0], corners[bl_i][1], mod, a.score)
                    quad = _try_decode_quad(gray, binary, tl, tr, bl, effort, try_mirrored=try_mirrored)
                    if quad is None:
                        continue
                    res, pts = quad
                    dup = False
                    for old_res, old_pts in (seen or []):
                        if old_res.text == res.text and polygon_iou(pts, old_pts) > 0.45:
                            dup = True
                            break
                    if not dup and all(r.text != res.text for r, _ in out):
                        out.append((res, pts))
                    if out:
                        return out
    return out


def _probe_binary(gray: np.ndarray, binary: np.ndarray, origin_scale: float,
                  effort: str, multi: bool, seen: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]],
                  options: DecodeOptions) -> list[BarcodeResult]:
    cands = _find_finder_candidates(binary, effort)
    if len(cands) < 3:
        return []
    raw = _group_and_decode(gray, binary, cands, effort, multi, seen,
                            try_mirrored=options.try_mirrored)
    if not raw and effort == "deep":
        raw = _recover_two_finder(gray, binary, cands, effort, seen,
                                  try_mirrored=options.try_mirrored)
    out: list[BarcodeResult] = []
    for res, pts in raw:
        if origin_scale != 1.0:
            pts = tuple((x * origin_scale, y * origin_scale) for x, y in pts)
        # 去重
        dup = False
        for or_, op in seen:
            if or_.text == res.text and polygon_iou(pts, op) > 0.45:
                dup = True
                break
        if dup:
            continue
        seen.append((res, pts))
        out.append(BarcodeResult(
            text=res.text,
            symbology="qrcode",
            raw_bytes=res.raw_bytes,
            points=pts,
            version=res.version,
            ec_level=res.ec_level,
            mask=res.mask,
            is_mirrored=res.mirrored,
            corrections=res.bit_errors,
        ))
    return out




def _trace_curved_boundaries(binary: np.ndarray, tl: FinderCandidate,
                             tr: FinderCandidate, bl: FinderCandidate,
                             dim: int, stations: int = 33
                             ) -> Optional[tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]]:
    """极坐标无关的轴向扫描 + 鲁棒切比雪夫拟合，提取强曲面二维码四条外边界。"""
    h, w = binary.shape
    avg_ms = (tl.module + tr.module + bl.module) / 3.0
    if avg_ms <= 0.0:
        return None
    max_sag = max(8.0, dim * avg_ms * 0.26)
    samples_n = 49
    finder_half = 4.2 * avg_ms

    def outer_edges(cand: FinderCandidate):
        cx, cy = int(round(cand.x)), int(round(cand.y))
        rad = int(round(finder_half * (cand.module / avg_ms)))
        xl = cx
        for x in range(max(0, cx - rad), min(w - 1, cx) + 1):
            if binary[cy, x]:
                xl = x
                break
        xr = cx
        for x in range(min(w - 1, cx + rad), max(0, cx) - 1, -1):
            if binary[cy, x]:
                xr = x
                break
        yt = cy
        for y in range(max(0, cy - rad), min(h - 1, cy) + 1):
            if binary[y, cx]:
                yt = y
                break
        yb = cy
        for y in range(min(h - 1, cy + rad), max(0, cy) - 1, -1):
            if binary[y, cx]:
                yb = y
                break
        return xl, xr, yt, yb

    qr_left, _, top_tl, _ = outer_edges(tl)
    _, qr_right, top_tr, _ = outer_edges(tr)
    _, _, _, qr_bottom = outer_edges(bl)
    qr_top = min(top_tl, top_tr)

    def scan(kind: int, along_a: float, along_b: float,
             axis_a: float, axis_b: float):
        ts: list[float] = []
        vs: list[float] = []
        amin = int(math.floor(min(axis_a, axis_b) - max_sag))
        amax = int(math.ceil(max(axis_a, axis_b) + max_sag))
        for i in range(samples_n):
            t = (i + 1.0) / (samples_n + 1.0)
            along = along_a + t * (along_b - along_a)
            ia = int(round(along))
            hit: Optional[int] = None
            if kind == 0:  # 上边：从外侧（y 小）向内扫描
                for y in range(max(0, amin), min(h - 1, amax) + 1):
                    if 0 <= ia < w and binary[y, ia]:
                        hit = y
                        break
            elif kind == 1:  # 下边：从外侧（y 大）向内扫描
                for y in range(min(h - 1, amax), max(0, amin) - 1, -1):
                    if 0 <= ia < w and binary[y, ia]:
                        hit = y
                        break
            elif kind == 2:  # 左边
                for x in range(max(0, amin), min(w - 1, amax) + 1):
                    if 0 <= ia < h and binary[ia, x]:
                        hit = x
                        break
            else:  # 右边
                for x in range(min(w - 1, amax), max(0, amin) - 1, -1):
                    if 0 <= ia < h and binary[ia, x]:
                        hit = x
                        break
            if hit is not None:
                ts.append(t)
                vs.append(float(hit) if kind in (0, 2) else float(-hit))
        return np.asarray(ts, dtype=np.float64), np.asarray(vs, dtype=np.float64)

    def fit(ts: np.ndarray, vs: np.ndarray) -> Optional[np.ndarray]:
        if ts.size < samples_n // 2:
            return None
        wts = np.ones(ts.size, dtype=np.float64)
        coef = None
        for _ in range(6):
            x = 2.0 * ts - 1.0
            van = np.polynomial.chebyshev.chebvander(x, 6)
            sw = np.sqrt(wts)
            coef, *_ = np.linalg.lstsq(van * sw[:, None], vs * sw, rcond=None)
            res = vs - van @ coef
            wts = np.where(res < -0.25 * avg_ms, 1.5,
                           np.where(res > 0.25 * avg_ms, 0.002, 1.0))
        return coef

    def eval_poly(coef: np.ndarray, t: np.ndarray) -> np.ndarray:
        x = 2.0 * t - 1.0
        return np.polynomial.chebyshev.chebvander(x, 6) @ coef

    tt = np.linspace(0.0, 1.0, stations)
    ts, vs = scan(0, qr_left, qr_right, qr_top, qr_top)
    coef = fit(ts, vs)
    if coef is None:
        return None
    top = np.stack([qr_left + tt * (qr_right - qr_left), eval_poly(coef, tt)], axis=1)

    ts, vs = scan(1, qr_left, qr_right, qr_bottom, qr_bottom)
    coef = fit(ts, vs)
    if coef is None:
        return None
    bottom = np.stack([qr_left + tt * (qr_right - qr_left), -eval_poly(coef, tt)], axis=1)

    l_top, l_bot = float(top[0, 1]), float(bottom[0, 1])
    r_top, r_bot = float(top[-1, 1]), float(bottom[-1, 1])
    ts, vs = scan(2, l_top, l_bot, float(top[0, 0]), float(bottom[0, 0]))
    coef = fit(ts, vs)
    if coef is None:
        return None
    left = np.stack([eval_poly(coef, tt), l_top + tt * (l_bot - l_top)], axis=1)

    ts, vs = scan(3, r_top, r_bot, float(top[-1, 0]), float(bottom[-1, 0]))
    coef = fit(ts, vs)
    if coef is None:
        return None
    right = np.stack([-eval_poly(coef, tt), r_top + tt * (r_bot - r_top)], axis=1)

    left[0] = top[0]
    left[-1] = bottom[0]
    right[0] = top[-1]
    right[-1] = bottom[-1]
    return top, bottom, left, right


def _coons_mapper(top: np.ndarray, bottom: np.ndarray, left: np.ndarray,
                  right: np.ndarray, dim: int):
    d = float(dim)
    n = len(top)
    c00, c10, c11, c01 = top[0], top[-1], bottom[-1], bottom[0]

    def interp(poly: np.ndarray, t: np.ndarray) -> np.ndarray:
        fi = np.clip(t, 0.0, 1.0) * (n - 1)
        i0 = np.clip(np.floor(fi).astype(np.int32), 0, n - 2)
        frac = (fi - i0)[:, None]
        return poly[i0] * (1.0 - frac) + poly[i0 + 1] * frac

    def mapper(pts: np.ndarray) -> np.ndarray:
        u = pts[:, 0] / d
        v = pts[:, 1] / d
        tv = interp(top, u)
        bv = interp(bottom, u)
        lv = interp(left, v)
        rv = interp(right, v)
        bil = ((c00 * (1.0 - u[:, None]) + c10 * u[:, None]) * (1.0 - v[:, None]) +
               (c01 * (1.0 - u[:, None]) + c11 * u[:, None]) * v[:, None])
        return ((1.0 - v[:, None]) * tv + v[:, None] * bv +
                (1.0 - u[:, None]) * lv + u[:, None] * rv - bil)
    return mapper


def _tps_mapper(top: np.ndarray, bottom: np.ndarray, left: np.ndarray,
                right: np.ndarray, dim: int,
                br_align: Optional[tuple[float, float]] = None):
    d = float(dim)
    cu: list[float] = []
    cv: list[float] = []
    tx: list[float] = []
    ty: list[float] = []

    def add(u: float, v: float, p) -> None:
        cu.append(u / d)
        cv.append(v / d)
        tx.append(float(p[0]))
        ty.append(float(p[1]))

    n = len(top)
    step = (n - 1) // 8
    for k in range(9):
        i = k * step
        t = i / float(n - 1)
        add(t * d, 0.0, top[i])
        add(t * d, d, bottom[i])
    for k in range(1, 8):
        i = k * step
        t = i / float(n - 1)
        add(0.0, t * d, left[i])
        add(d, t * d, right[i])
    if br_align is not None:
        add(d - 6.5, d - 6.5, br_align)

    cu_a = np.asarray(cu, dtype=np.float64)
    cv_a = np.asarray(cv, dtype=np.float64)
    tx_a = np.asarray(tx, dtype=np.float64)
    ty_a = np.asarray(ty, dtype=np.float64)
    m = cu_a.size
    du = cu_a[:, None] - cu_a[None, :]
    dv = cv_a[:, None] - cv_a[None, :]
    r2 = du * du + dv * dv
    kern = np.where(r2 >= 1e-12, 0.5 * r2 * np.log(np.maximum(r2, 1e-300)), 0.0)
    kern += np.eye(m) * 1e-4
    pmat = np.stack([np.ones(m), cu_a, cv_a], axis=1)
    amat = np.zeros((m + 3, m + 3), dtype=np.float64)
    amat[:m, :m] = kern
    amat[:m, m:] = pmat
    amat[m:, :m] = pmat.T
    rhs = np.zeros((m + 3, 2), dtype=np.float64)
    rhs[:m, 0] = tx_a
    rhs[:m, 1] = ty_a
    try:
        sol = np.linalg.solve(amat, rhs)
    except np.linalg.LinAlgError:
        return None
    w = sol[:m]
    aff = sol[m:]

    def mapper(pts: np.ndarray) -> np.ndarray:
        u = pts[:, 0] / d
        v = pts[:, 1] / d
        du_ = u[:, None] - cu_a[None, :]
        dv_ = v[:, None] - cv_a[None, :]
        r2_ = du_ * du_ + dv_ * dv_
        k_ = np.where(r2_ >= 1e-12, 0.5 * r2_ * np.log(np.maximum(r2_, 1e-300)), 0.0)
        return np.stack([np.ones(u.size), u, v], axis=1) @ aff + k_ @ w
    return mapper


def _sample_mapped(gray: np.ndarray, binary: np.ndarray, dim: int,
                   mapped: np.ndarray):
    """按给定映射坐标采样二值/灰度矩阵及置信度（曲面/TPS 兜底使用）。"""
    vals = sample_bilinear(gray, mapped[:, 0], mapped[:, 1]).reshape(dim, dim)
    gv = np.clip(vals, 0, 255).astype(np.uint8)
    t = otsu_threshold(gv)
    mat = (gv <= t)
    margin = np.abs(gv.astype(np.float64) - t) / 128.0
    fv = gv.astype(np.float64)
    pad = np.pad(fv, 1, mode="edge")
    stack = np.stack([pad[dr:dr + dim, dc:dc + dim] for dr in range(3) for dc in range(3)], axis=0)
    local_range = stack.max(axis=0) - stack.min(axis=0)
    contrast = np.clip((local_range - 16.0) / 120.0, 0.0, 1.0)
    conf = np.clip(np.minimum(margin, contrast) * 255.0, 0, 255).astype(np.int32)
    xs = np.clip(np.round(mapped[:, 0]).astype(np.int32), 0, binary.shape[1] - 1)
    ys = np.clip(np.round(mapped[:, 1]).astype(np.int32), 0, binary.shape[0] - 1)
    bmat = binary[ys, xs].reshape(dim, dim)
    return bmat.tolist(), mat.tolist(), conf.tolist()


def _decode_with_mapper(gray: np.ndarray, binary: np.ndarray, dim: int, mapper,
                        try_mirrored: bool = True):
    g = np.arange(dim, dtype=np.float64) + 0.5
    rr, cc = np.meshgrid(g, g, indexing="ij")
    pts = np.stack([cc.ravel(), rr.ravel()], axis=1)
    mapped = mapper(pts)
    bmat, gmat, conf = _sample_mapped(gray, binary, dim, mapped)
    result = None
    if _finder_consistency(gmat, dim) >= 0.68:
        try:
            result = decode_qr_matrix(gmat, conf, max_format_dist=2,
                                      try_mirrored=try_mirrored)
        except Exception:
            result = None
    if result is None:
        try:
            result = decode_qr_matrix(bmat, max_format_dist=2,
                                      try_mirrored=try_mirrored)
        except Exception:
            result = None
    if result is None:
        try:
            result = decode_qr_matrix(gmat, conf, max_format_dist=1,
                                      try_mirrored=try_mirrored)
        except Exception:
            result = None
    if result is None:
        return None
    corners = mapper(np.array([[0.0, 0.0], [float(dim), 0.0],
                               [float(dim), float(dim)], [0.0, float(dim)]]))
    pts_out = tuple((float(p[0]), float(p[1])) for p in corners)
    return result, pts_out


def _decode_deformed_quad(gray: np.ndarray, binary: np.ndarray,
                          tl: FinderCandidate, tr: FinderCandidate,
                          bl: FinderCandidate, dim: int, try_mirrored: bool = True):
    """曲面/褶皱兜底：轴向边界追踪 → Coons 曲面片 → 正则化 TPS（带右下对齐锚点）。"""
    traced = _trace_curved_boundaries(binary, tl, tr, bl, dim)
    if traced is None:
        return None
    top, bottom, left, right = traced
    coons = _coons_mapper(top, bottom, left, right, dim)
    out = _decode_with_mapper(gray, binary, dim, coons, try_mirrored=try_mirrored)
    if out is not None:
        return out
    pred = coons(np.array([[dim - 6.5, dim - 6.5]]))[0]
    module = (tl.module + tr.module + bl.module) / 3.0
    align_cands = _alignment_candidates(binary, float(pred[0]), float(pred[1]),
                                        module, radius_factor=4.0)
    for br in align_cands[:2]:
        tps = _tps_mapper(top, bottom, left, right, dim, br)
        if tps is None:
            continue
        out = _decode_with_mapper(gray, binary, dim, tps, try_mirrored=try_mirrored)
        if out is not None:
            return out
    if not align_cands:
        tps = _tps_mapper(top, bottom, left, right, dim, None)
        if tps is not None:
            return _decode_with_mapper(gray, binary, dim, tps, try_mirrored=try_mirrored)
    return None


def _recover_deformed(gray: np.ndarray, seen: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]],
                      try_mirrored: bool = True):
    """强曲面/褶皱深档兜底：仅在定位图案足够强时执行，避免噪声图开销。"""
    base_bin = binarize_global(gray)
    bt = otsu_threshold(gray)
    low_thr = int(bt * 0.62) if bt > 60 else bt
    masks = [base_bin]
    if low_thr < bt:
        low_mask = (gray <= low_thr)
        frac = float(low_mask.mean())
        if 0.002 <= frac <= 0.75:
            masks.append(low_mask)
    for binary in masks:
        cands = _find_finder_candidates(binary, "deep")
        strong = [c for c in cands if c.score >= 8.0 and c.module >= 2.5]
        if len(strong) < 3:
            continue
        strong = strong[:5]
        triples = []
        for i in range(len(strong)):
            for j in range(i + 1, len(strong)):
                for k in range(j + 1, len(strong)):
                    geom = _triple_geometry(strong[i], strong[j], strong[k])
                    if geom is None:
                        continue
                    triples.append((-(strong[i].score + strong[j].score + strong[k].score), i, j, k, geom))
        triples.sort(key=lambda item: item[0])
        for _, i, j, k, geom in triples[:4]:
            right, a, b, d1, d2 = geom
            pts = [strong[i], strong[j], strong[k]]
            tl, tr, bl = pts[right], pts[a], pts[b]
            module = (tl.module + tr.module + bl.module) / 3.0
            raw_dim = (d1 + d2) / (2.0 * module) + 7.0
            base_dim = 17 + 4 * max(1, int(round((round(raw_dim) - 17) / 4.0)))
            dims = [base_dim, base_dim - 4, base_dim + 4]
            dims = [d for d in sorted(set(dims), key=lambda dval: abs(dval - raw_dim))
                    if 21 <= d <= 177 and (d - 17) % 4 == 0]
            for dim in dims:
                if not (0.45 * dim * module <= min(d1, d2) <= 1.35 * dim * module):
                    continue
                out = _decode_deformed_quad(gray, binary, tl, tr, bl, dim, try_mirrored=try_mirrored)
                if out is None:
                    continue
                res, pts_out = out
                dup = any(old_res.text == res.text and polygon_iou(pts_out, old_pts) > 0.45
                          for old_res, old_pts in seen)
                if not dup:
                    return [(res, pts_out)]
    return []


def decode_qr_all(image, options: Optional[DecodeOptions] = None,
                  multi: bool = True) -> list[BarcodeResult]:
    """检测并解码图中的全部 QR 码（支持反色、旋转、透视、低对比、彩色通道回退）。"""
    opts = options or DecodeOptions()
    if not type_filter_allows(opts.enabled_types, "qr"):
        return []
    gray = load_gray(image)
    rgb = None
    try:
        rgb = load_rgb(image)
    except Exception:
        rgb = None
    effort = opts.effort if opts.effort in ("fast", "balanced", "deep") else "balanced"
    seen: list[tuple[QRDecodeResult, tuple[tuple[float, float], ...]]] = []
    results: list[BarcodeResult] = []
    _SMALL_CROP_CACHE.clear()

    # 预处理变体按命中成本从低到高；每命中后若为单码模式立即返回
    bin_variants: list[tuple[np.ndarray, np.ndarray, float]] = []
    bin_variants.append((gray, binarize_global(gray), 1.0))
    if opts.allow_inverted:
        bin_variants.append((gray, binarize_global(gray, invert=True), 1.0))
    if effort != "fast":
        bin_variants.append((gray, binarize_adaptive(gray), 1.0))
        if opts.allow_inverted:
            bin_variants.append((gray, binarize_adaptive(gray, invert=True), 1.0))
        bin_variants.append((gray, binarize_sauvola(gray), 1.0))
        if opts.allow_inverted:
            bin_variants.append((gray, binarize_sauvola(gray, invert=True), 1.0))

    for g, b, scale in bin_variants:
        res = _probe_binary(g, b, scale, effort, multi, seen, opts)
        results.extend(res)
        if not multi and results:
            break
        if opts.max_results and len(results) >= opts.max_results:
            break

    # 彩色通道回退：彩色反光/单通道对比更强
    if not results and rgb is not None:
        chans = [rgb[:, :, 0], rgb[:, :, 1], rgb[:, :, 2]]
        # 也尝试最大通道（去掉高光饱和通道影响）
        chans.append(np.max(rgb, axis=2))
        for ch in chans:
            if ch.dtype != np.uint8:
                ch = np.clip(ch, 0, 255).astype(np.uint8)
            for inv in ([False, True] if opts.allow_inverted and effort != "fast" else [False]):
                b = binarize_adaptive(ch, invert=inv) if effort != "fast" else binarize_global(ch, invert=inv)
                res = _probe_binary(ch, b, 1.0, effort, multi, seen, opts)
                results.extend(res)
                if not multi and results:
                    return results[:opts.max_results or None] if opts.max_results else results
            if results and not multi:
                break

    # 小图/模糊上采样回退
    if not results and effort != "fast" and min(gray.shape[:2]) <= 320:
        up = _upscale_gray(gray, 2.0)
        for inv in ([False, True] if opts.allow_inverted else [False]):
            b = binarize_global(up, invert=inv)
            res = _probe_binary(up, b, 2.0, effort, multi, seen, opts)
            results.extend(res)
            if not multi and results:
                break

    # 强曲面/褶皱深档兜底：常规单应与局部网格失败后，尝试边界 Coons/TPS 反演采样
    if not results and effort == "deep":
        raw_def = _recover_deformed(gray, seen, try_mirrored=opts.try_mirrored)
        for res, pts in raw_def:
            dup = any(old_res.text == res.text and polygon_iou(pts, old_pts) > 0.45
                      for old_res, old_pts in seen)
            if dup:
                continue
            seen.append((res, pts))
            results.append(BarcodeResult(
                text=res.text,
                symbology="qrcode",
                raw_bytes=res.raw_bytes,
                points=pts,
                version=res.version,
                ec_level=res.ec_level))

    if opts.max_results and opts.max_results > 0:
        results = results[:opts.max_results]
    return results


def decode_qr(image, options: Optional[DecodeOptions] = None) -> BarcodeResult:
    """检测并解码单个 QR 码，失败抛出 DecodeError。"""
    opts = options or DecodeOptions(multi=False)
    results = decode_qr_all(image, opts, multi=False)
    if not results:
        from .common import DecodeError
        raise DecodeError("decoder: no QR code found")
    return results[0]
