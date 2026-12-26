"""跨平台确定性水印载体渲染器。

与 Objective-C `QCCarrierRender.h` 使用完全一致的整数坐标/采样/混合公式，
同一尺寸和载体类型在 iOS 与 Python 生成的载体像素逐字节一致：

- 所有形状坐标使用 1/200 像素固定单位（S = 200）；
- 每个像素做 4×4 子采样（采样点位于 1/8、3/8、5/8、7/8 像素）；
- 渐变与形状颜色使用整数插值、半上取整，避免浮点平台差异；
- 圆角矩形使用精确整数距离判定，椭圆使用同一表达式的双精度归一化判定。

载体类型：
- kind = 0：默认浅色载体（盲水印固定帧/核心帧默认生成）；
- kind = 1：中性灰载体（扩展帧与空白载体）；
- kind = 2：标准 DCT 水印浅色载体。
"""

from __future__ import annotations

from typing import Tuple

import numpy as np

S = 200  # 每像素固定细分数：百分比坐标 w*percent*S/100 均为整数

Color = Tuple[int, int, int, int]


def _cdiv(a: int, b: int) -> int:
    """向零截断整数除法，与 C 语言 `a / b` 一致。"""
    if b <= 0:
        raise ValueError("denominator must be positive")
    return a // b if a >= 0 else -((-a) // b)


def _gradient(width: int, height: int,
              c0: Tuple[int, int, int], c1: Tuple[int, int, int], c2: Tuple[int, int, int],
              mid_num: int, mid_den: int) -> np.ndarray:
    """按 top-left → bottom-right 方向生成三色渐变 RGBA8（alpha=255）。

    t = (x + y) / (width + height)，在 t = mid_num/mid_den 处分段线性插值。
    """
    yy, xx = np.mgrid[0:height, 0:width].astype(np.int64)
    num = xx + yy
    den = width + height
    threshold = den * mid_num
    left = num * mid_den <= threshold
    # 左半段：u = num / den / (mid_num / mid_den)
    total_left = threshold if threshold > 0 else 1
    weight_left = num * mid_den
    # 右半段：u = (num*mid_den - den*mid_num) / (den*(mid_den-mid_num))
    total_right = den * (mid_den - mid_num) if mid_den > mid_num else 1
    weight_right = num * mid_den - threshold
    out = np.empty((height, width, 4), dtype=np.uint8)
    for c in range(3):
        left_num = (c0[c] * (total_left - weight_left) + c1[c] * weight_left)
        left_val = (left_num + total_left // 2) // total_left
        right_num = (c1[c] * (total_right - weight_right) + c2[c] * weight_right)
        right_val = (right_num + total_right // 2) // total_right
        out[:, :, c] = np.where(left, left_val, right_val).astype(np.uint8)
    out[:, :, 3] = 255
    return out


def _bbox_pixels(box: Tuple[int, int, int, int], width: int, height: int):
    """把 S 单位形状包围盒转换为裁剪后的像素范围 [px0,px1) × [py0,py1)。"""
    x0, y0, x1, y1 = box
    px0 = max(0, _cdiv(x0, S) - 1)
    py0 = max(0, _cdiv(y0, S) - 1)
    px1 = min(width, _cdiv(x1, S) + 2)
    py1 = min(height, _cdiv(y1, S) + 2)
    if px1 <= px0 or py1 <= py0:
        return None
    return px0, py0, px1, py1


def _ellipse_cov(box: Tuple[int, int, int, int], width: int, height: int) -> Tuple[Tuple[int, int, int, int], np.ndarray]:
    x0, y0, x1, y1 = box
    world = (x0, y0, x1, y1)
    clipped = _bbox_pixels(world, width, height)
    px0, py0, px1, py1 = clipped
    cov = np.zeros((py1 - py0, px1 - px0), dtype=np.int16)
    cx = (x0 + x1) * 0.5
    cy = (y0 + y1) * 0.5
    rx = (x1 - x0) * 0.5
    ry = (y1 - y0) * 0.5
    xs = np.arange(px0, px1, dtype=np.int64) * S
    ys = np.arange(py0, py1, dtype=np.int64) * S
    for sy in range(4):
        yy = (ys + (2 * sy + 1) * (S // 8)).astype(np.float64)
        v = (yy - cy) / ry
        for sx in range(4):
            xx = (xs + (2 * sx + 1) * (S // 8)).astype(np.float64)
            u = (xx - cx) / rx
            mask = (u[None, :] * u[None, :] + v[:, None] * v[:, None]) <= 1.0
            cov += mask.astype(np.int16)
    return clipped, cov


def _rect_mask(X: np.ndarray, Y: np.ndarray, box: Tuple[int, int, int, int]) -> np.ndarray:
    x0, y0, x1, y1 = box
    return (X >= x0) & (X < x1) & (Y >= y0) & (Y < y1)


def _rounded_mask(X: np.ndarray, Y: np.ndarray, box: Tuple[int, int, int, int], radius: int) -> np.ndarray:
    x0, y0, x1, y1 = box
    if x1 <= x0 or y1 <= y0:
        return np.zeros((np.size(Y), np.size(X)), dtype=bool)
    r = max(0, min(radius, (x1 - x0) // 2, (y1 - y0) // 2))
    inside = (X >= x0) & (X < x1) & (Y >= y0) & (Y < y1)
    dx = np.maximum(0, np.maximum(x0 + r - X, X - (x1 - r)))
    dy = np.maximum(0, np.maximum(y0 + r - Y, Y - (y1 - r)))
    return inside & (dx * dx + dy * dy <= r * r)


def _rounded_ring_cov(outer: Tuple[int, int, int, int], inner: Tuple[int, int, int, int],
                      outer_r: int, inner_r: int, width: int, height: int):
    clipped = _bbox_pixels(outer, width, height)
    px0, py0, px1, py1 = clipped
    cov = np.zeros((py1 - py0, px1 - px0), dtype=np.int16)
    xs = np.arange(px0, px1, dtype=np.int64) * S
    ys = np.arange(py0, py1, dtype=np.int64) * S
    for sy in range(4):
        yy = ys + (2 * sy + 1) * (S // 8)
        for sx in range(4):
            xx = xs + (2 * sx + 1) * (S // 8)
            X = xx[None, :]
            Y = yy[:, None]
            cov += (_rounded_mask(X, Y, outer, outer_r) &
                    ~_rounded_mask(X, Y, inner, inner_r)).astype(np.int16)
    return clipped, cov


def _rect_cov(box: Tuple[int, int, int, int], width: int, height: int):
    clipped = _bbox_pixels(box, width, height)
    px0, py0, px1, py1 = clipped
    cov = np.zeros((py1 - py0, px1 - px0), dtype=np.int16)
    xs = np.arange(px0, px1, dtype=np.int64) * S
    ys = np.arange(py0, py1, dtype=np.int64) * S
    for sy in range(4):
        yy = ys + (2 * sy + 1) * (S // 8)
        for sx in range(4):
            xx = xs + (2 * sx + 1) * (S // 8)
            cov += _rect_mask(xx[None, :], yy[:, None], box).astype(np.int16)
    return clipped, cov


def _rounded_cov(box: Tuple[int, int, int, int], radius: int, width: int, height: int):
    clipped = _bbox_pixels(box, width, height)
    px0, py0, px1, py1 = clipped
    cov = np.zeros((py1 - py0, px1 - px0), dtype=np.int16)
    xs = np.arange(px0, px1, dtype=np.int64) * S
    ys = np.arange(py0, py1, dtype=np.int64) * S
    for sy in range(4):
        yy = ys + (2 * sy + 1) * (S // 8)
        for sx in range(4):
            xx = xs + (2 * sx + 1) * (S // 8)
            cov += _rounded_mask(xx[None, :], yy[:, None], box, radius).astype(np.int16)
    return clipped, cov


def _blend(out: np.ndarray, clipped: Tuple[int, int, int, int], cov: np.ndarray, color: Color) -> None:
    """整数 source-over 混合（与 C 渲染器逐位一致）。"""
    px0, py0, px1, py1 = clipped
    r, g, b, a = color
    weight = cov.astype(np.int64) * int(a)
    if not np.any(weight):
        return
    region = out[py0:py1, px0:px1, :3]
    dst = region.astype(np.int64)
    denom = 16 * 255
    src = np.array([r, g, b], dtype=np.int64)
    num = dst * (denom - weight[:, :, None]) + src[None, None, :] * weight[:, :, None]
    region[:, :, :] = ((num + denom // 2) // denom).astype(np.uint8)


def _apply_shape(out: np.ndarray, kind: str, box, color: Color, radius: int = 0,
                 inner: Tuple[int, int, int, int] = None, inner_radius: int = 0) -> None:
    height, width = out.shape[:2]
    if kind == "ellipse":
        clipped, cov = _ellipse_cov(box, width, height)
    elif kind == "rect":
        clipped, cov = _rect_cov(box, width, height)
    elif kind == "rrect":
        clipped, cov = _rounded_cov(box, radius, width, height)
    elif kind == "ring":
        clipped, cov = _rounded_ring_cov(box, inner, radius, inner_radius, width, height)
    else:
        raise ValueError(f"unknown shape kind: {kind}")
    _blend(out, clipped, cov, color)


def render_carrier_pixels(width: int, height: int, kind: int) -> np.ndarray:
    """生成指定类型载体像素，返回 (height, width, 4) uint8 RGBA 数组。"""
    w, h = int(width), int(height)
    min_side = min(w, h)
    if kind == 1:  # 中性灰载体
        out = _gradient(w, h, (92, 107, 128), (120, 130, 145), (105, 117, 138), 1, 2)
        _apply_shape(out, "ellipse",
                     (_cdiv(w * 10 * S, 100),
                      _cdiv((h * 100 - h * 14 - w * 42) * S, 100),
                      _cdiv(w * 10 * S, 100) + _cdiv(w * 42 * S, 100),
                      _cdiv((h * 100 - h * 14 - w * 42) * S, 100) + _cdiv(w * 42 * S, 100)),
                     (158, 168, 184, 56))
        _apply_shape(out, "ellipse",
                     (_cdiv(w * 56 * S, 100),
                      _cdiv((h * 100 - h * 55 - w * 36) * S, 100),
                      _cdiv(w * 56 * S, 100) + _cdiv(w * 36 * S, 100),
                      _cdiv((h * 100 - h * 55 - w * 36) * S, 100) + _cdiv(w * 36 * S, 100)),
                     (163, 153, 184, 51))
        card = (_cdiv(w * 15 * S, 100),
                _cdiv((h * 100 - h * 28 - h * 40) * S, 100),
                _cdiv(w * 15 * S, 100) + _cdiv(w * 70 * S, 100),
                _cdiv((h * 100 - h * 28 - h * 40) * S, 100) + _cdiv(h * 40 * S, 100))
        radius = _cdiv(min_side * 45 * S, 1000)
        _apply_shape(out, "rrect", card, (153, 161, 173, 140), radius=radius)
        lw = max(_cdiv(1500 * S, 1000), _cdiv(min_side * 4 * S, 1000))
        inner = (card[0] + lw, card[1] + lw, card[2] - lw, card[3] - lw)
        _apply_shape(out, "ring", card, (179, 186, 199, 140), radius=radius,
                     inner=inner, inner_radius=max(0, radius - lw))
        return out

    if kind == 2:  # 标准 DCT 载体
        out = _gradient(w, h, (222, 235, 252), (245, 247, 252), (232, 227, 252), 52, 100)
        _apply_shape(out, "ellipse",
                     (_cdiv(w * 58 * S, 100),
                      _cdiv((h * 100 - h * 56 - w * 52) * S, 100),
                      _cdiv(w * 58 * S, 100) + _cdiv(w * 52 * S, 100),
                      _cdiv((h * 100 - h * 56 - w * 52) * S, 100) + _cdiv(w * 52 * S, 100)),
                     (194, 214, 252, 115))
        _apply_shape(out, "ellipse",
                     (_cdiv(-w * 18 * S, 100),
                      _cdiv((h * 100 - h * 6 - w * 55) * S, 100),
                      _cdiv(-w * 18 * S, 100) + _cdiv(w * 55 * S, 100),
                      _cdiv((h * 100 - h * 6 - w * 55) * S, 100) + _cdiv(w * 55 * S, 100)),
                     (219, 204, 252, 102))
        _apply_shape(out, "ellipse",
                     (_cdiv(w * 36 * S, 100),
                      _cdiv((h * 100 - h * 68 - w * 38) * S, 100),
                      _cdiv(w * 36 * S, 100) + _cdiv(w * 38 * S, 100),
                      _cdiv((h * 100 - h * 68 - w * 38) * S, 100) + _cdiv(w * 38 * S, 100)),
                     (255, 255, 255, 97))
        card = (_cdiv(w * 20 * S, 100),
                _cdiv((h * 100 - h * 24 - h * 52) * S, 100),
                _cdiv(w * 20 * S, 100) + _cdiv(w * 60 * S, 100),
                _cdiv((h * 100 - h * 24 - h * 52) * S, 100) + _cdiv(h * 52 * S, 100))
        radius = 28 * S
        _apply_shape(out, "rrect", card, (255, 255, 255, 140), radius=radius)
        lw = 2 * S
        inner = (card[0] + lw, card[1] + lw, card[2] - lw, card[3] - lw)
        _apply_shape(out, "ring", card, (184, 204, 245, 191), radius=radius,
                     inner=inner, inner_radius=max(0, radius - lw))
        card_x0, card_y0, card_x1, card_y1 = card
        card_w = card_x1 - card_x0
        card_h = card_y1 - card_y0
        inset = _cdiv(card_w * 14, 100)
        # 把卡片顶边换算回 CoreGraphics 底坐标，还原原实现的横线位置。
        card_y_cg = h * S - card_y1
        for i in range(4):
            y_cg = card_y_cg + _cdiv(card_h * (i + 1), 5)
            y_center = h * S - y_cg
            line = (card_x0 + inset, y_center - S, card_x1 - inset, y_center + S)
            _apply_shape(out, "rect", line, (179, 199, 242, 89))
        return out

    # kind == 0：默认浅色载体（盲水印固定帧 / 核心帧）
    out = _gradient(w, h, (208, 221, 240), (231, 234, 242), (218, 213, 241), 1, 2)
    _apply_shape(out, "ellipse",
                 (_cdiv(w * 10 * S, 100),
                  _cdiv((h * 100 - h * 14 - w * 42) * S, 100),
                  _cdiv(w * 10 * S, 100) + _cdiv(w * 42 * S, 100),
                  _cdiv((h * 100 - h * 14 - w * 42) * S, 100) + _cdiv(w * 42 * S, 100)),
                 (255, 255, 255, 80))
    _apply_shape(out, "ellipse",
                 (_cdiv(w * 56 * S, 100),
                  _cdiv((h * 100 - h * 55 - w * 36) * S, 100),
                  _cdiv(w * 56 * S, 100) + _cdiv(w * 36 * S, 100),
                  _cdiv((h * 100 - h * 55 - w * 36) * S, 100) + _cdiv(w * 36 * S, 100)),
                 (255, 255, 255, 80))
    card = (_cdiv(w * 12 * S, 100),
            _cdiv((h * 100 - h * 30 - h * 34) * S, 100),
            _cdiv(w * 12 * S, 100) + _cdiv(w * 76 * S, 100),
            _cdiv((h * 100 - h * 30 - h * 34) * S, 100) + _cdiv(h * 34 * S, 100))
    radius = _cdiv(min_side * 45 * S, 1000)
    _apply_shape(out, "rrect", card, (255, 255, 255, 190), radius=radius)

    card_x0, card_y0, card_x1, card_y1 = card
    icon_x0 = _cdiv(w * 50 * S, 100) - _cdiv(min_side * 75 * S, 1000)
    icon_y0 = h * S - _cdiv((h * 375) * S, 1000) - _cdiv(min_side * 150 * S, 1000)
    icon_size = _cdiv(min_side * 150 * S, 1000)
    _apply_shape(out, "ellipse", (icon_x0, icon_y0, icon_x0 + icon_size, icon_y0 + icon_size),
                 (41, 82, 143, 224))

    hline1 = max(2 * S, _cdiv(h * 14 * S, 1000))
    y1_top = h * S - _cdiv(h * 49 * S, 100) - hline1
    x1 = _cdiv(w * 50 * S, 100) - _cdiv(w * 18 * S, 100)
    _apply_shape(out, "rect", (x1, y1_top, x1 + _cdiv(w * 36 * S, 100), y1_top + hline1),
                 (46, 87, 148, 184))
    hline2 = max(2 * S, _cdiv(h * 10 * S, 1000))
    y2_top = h * S - _cdiv(h * 53 * S, 100) - hline2
    x2 = _cdiv(w * 50 * S, 100) - _cdiv(w * 12 * S, 100)
    _apply_shape(out, "rect", (x2, y2_top, x2 + _cdiv(w * 24 * S, 100), y2_top + hline2),
                 (46, 87, 148, 184))
    return out