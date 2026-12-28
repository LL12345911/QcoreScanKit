"""Python 条码解码公共类型、图像载入与二值化/几何工具。"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional, Sequence, Union

import numpy as np
from PIL import Image, ImageOps

ImageLike = Union[str, Path, Image.Image, np.ndarray]


@dataclass
class DecodeOptions:
    """通用解码选项，命名与 iOS QC*DecodeOptions 对齐。"""
    multi: bool = False
    enabled_types: Optional[Sequence[str]] = None
    max_results: int = 0
    time_budget_ms: int = 0
    effort: str = "balanced"       # fast / balanced / deep
    pure_barcode: bool = False
    return_unreadable: bool = False
    allow_inverted: bool = True
    try_mirrored: bool = True


@dataclass
class BarcodeResult:
    text: str
    symbology: str
    raw_bytes: bytes = b""
    points: tuple[tuple[float, float], ...] = ()
    orientation: int = 0
    is_mirrored: bool = False
    version: int = 0
    ec_level: str = ""
    mask: int = -1
    addon_text: str = ""
    corrections: int = 0
    extra: dict[str, Any] = field(default_factory=dict)


class DecodeError(ValueError):
    """解码失败统一异常。"""


SYMBOLOGY_ALIASES = {
    "qr": "qr", "qrcode": "qr",
    "oned": "1d", "1d": "1d", "barcode": "1d", "code128": "1d", "ean": "1d",
    "datamatrix": "datamatrix", "dm": "datamatrix", "data-matrix": "datamatrix",
    "data matrix": "datamatrix",
    "aztec": "aztec",
    "pdf417": "pdf417",
    "maxicode": "maxicode",
    "twod": "2d", "2d": "2d",
}
ALL_SYMBOLOGIES = ("qr", "1d", "datamatrix", "aztec", "pdf417", "maxicode")
_TWO_D_SYMBOLOGIES = ("datamatrix", "aztec", "pdf417", "maxicode")


def normalize_symbologies(symbologies) -> list[str]:
    """规范化码制过滤参数；未知码制抛出 DecodeError，空参数表示全部码制。"""
    if symbologies is None:
        return list(ALL_SYMBOLOGIES)
    if isinstance(symbologies, str):
        raw_items = [symbologies] if symbologies.strip() else []
    else:
        raw_items = list(symbologies)
    if not raw_items:
        return list(ALL_SYMBOLOGIES)
    out: list[str] = []
    for raw in raw_items:
        text = str(raw).strip()
        if not text:
            continue
        key = SYMBOLOGY_ALIASES.get(text.lower())
        if key is None:
            raise DecodeError(f"unknown symbology: {raw}")
        keys = _TWO_D_SYMBOLOGIES if key == "2d" else (key,)
        for item in keys:
            if item not in out:
                out.append(item)
    if not out:
        return list(ALL_SYMBOLOGIES)
    return out


def type_filter_allows(enabled_types, kind: str) -> bool:
    """判断 DecodeOptions.enabled_types 是否允许指定码制；空值表示不过滤。"""
    if not enabled_types:
        return True
    raw_items = [enabled_types] if isinstance(enabled_types, str) else list(enabled_types)
    if not raw_items:
        return True
    allowed: list[str] = []
    for raw in raw_items:
        text = str(raw).strip()
        if not text:
            continue
        key = SYMBOLOGY_ALIASES.get(text.lower())
        if key is None:
            continue
        keys = _TWO_D_SYMBOLOGIES if key == "2d" else (key,)
        allowed.extend(keys)
    return kind in allowed


def load_gray(image: ImageLike, background: int = 255) -> np.ndarray:
    """载入为 uint8 灰度数组；RGBA 先按白底合成，JPEG 自动应用 EXIF 方向。"""
    if isinstance(image, np.ndarray):
        arr = image
        if arr.ndim == 2:
            if arr.dtype != np.uint8:
                if arr.dtype.kind == "f" and arr.size and float(np.nanmax(arr)) <= 1.5:
                    arr = arr * 255.0
                arr = np.clip(arr, 0, 255).astype(np.uint8)
            return np.ascontiguousarray(arr)
        if arr.ndim == 3 and arr.shape[2] in (1, 3, 4):
            if arr.shape[2] == 1:
                return np.ascontiguousarray(arr[:, :, 0].astype(np.uint8))
            if arr.shape[2] == 4:
                rgb = arr[:, :, :3].astype(np.float32)
                alpha = arr[:, :, 3:4].astype(np.float32) / 255.0
                rgb = rgb * alpha + background * (1.0 - alpha)
                arr = np.clip(rgb, 0, 255).astype(np.uint8)
            else:
                arr = arr.astype(np.uint8)
            return np.ascontiguousarray(
                (0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]).astype(np.uint8))
        raise DecodeError(f"unsupported ndarray shape {arr.shape}")

    if isinstance(image, Image.Image):
        im = image
    else:
        path = Path(image).expanduser()
        if not path.exists():
            raise DecodeError(f"image not found: {path}")
        im = Image.open(path)
        try:
            im = ImageOps.exif_transpose(im)
        except Exception:
            pass

    if im.mode in ("RGBA", "LA") or (im.mode == "P" and "transparency" in im.info):
        rgba = im.convert("RGBA")
        arr = np.asarray(rgba).astype(np.float32)
        alpha = arr[:, :, 3:4] / 255.0
        rgb = arr[:, :, :3] * alpha + background * (1.0 - alpha)
        gray = 0.299 * rgb[:, :, 0] + 0.587 * rgb[:, :, 1] + 0.114 * rgb[:, :, 2]
        return np.clip(gray, 0, 255).astype(np.uint8)
    return np.asarray(im.convert("L"), dtype=np.uint8)


def load_rgb(image: ImageLike, background: int = 255) -> np.ndarray:
    """载入为 uint8 RGB 数组（用于彩色通道反光回退）。"""
    if isinstance(image, np.ndarray):
        arr = image
        if arr.ndim == 2:
            arr = np.stack([arr, arr, arr], axis=2)
        elif arr.ndim == 3 and arr.shape[2] == 4:
            a = arr[:, :, 3:4].astype(np.float32) / 255.0
            arr = np.clip(arr[:, :, :3] * a + background * (1 - a), 0, 255).astype(np.uint8)
        elif arr.ndim == 3 and arr.shape[2] == 1:
            arr = np.repeat(arr, 3, axis=2)
        return np.ascontiguousarray(arr.astype(np.uint8))
    if isinstance(image, Image.Image):
        im = image
    else:
        im = Image.open(Path(image).expanduser())
        try:
            im = ImageOps.exif_transpose(im)
        except Exception:
            pass
    if im.mode in ("RGBA", "LA") or (im.mode == "P" and "transparency" in im.info):
        rgba = np.asarray(im.convert("RGBA")).astype(np.float32)
        a = rgba[:, :, 3:4] / 255.0
        return np.clip(rgba[:, :, :3] * a + background * (1 - a), 0, 255).astype(np.uint8)
    return np.asarray(im.convert("RGB"), dtype=np.uint8)


def otsu_threshold(gray: np.ndarray, invert: bool = False) -> int:
    """全局 Otsu 阈值；invert=True 返回反色二值图所用阈值比较方向在外部处理。"""
    g = np.asarray(gray, dtype=np.uint8)
    hist = np.bincount(g.ravel(), minlength=256).astype(np.float64)
    total = hist.sum()
    if total <= 0:
        return 127
    sum_all = float(np.dot(np.arange(256), hist))
    sum_b = 0.0
    w_b = 0.0
    best_var = -1.0
    best_t = 127
    for t in range(256):
        w_b += hist[t]
        if w_b == 0:
            continue
        w_f = total - w_b
        if w_f == 0:
            break
        sum_b += t * hist[t]
        m_b = sum_b / w_b
        m_f = (sum_all - sum_b) / w_f
        var = w_b * w_f * (m_b - m_f) ** 2
        if var > best_var:
            best_var = var
            best_t = t
    return best_t


def binarize_global(gray: np.ndarray, threshold: Optional[int] = None,
                    invert: bool = False) -> np.ndarray:
    t = otsu_threshold(gray) if threshold is None else threshold
    return (gray > t) if invert else (gray <= t)


def _box_mean(arr: np.ndarray, radius: int) -> np.ndarray:
    """积分图均值滤波，返回与原图同形状 float64。"""
    pad = np.pad(arr.astype(np.float64), ((1, 0), (1, 0)), mode="edge")
    integral = pad.cumsum(axis=0).cumsum(axis=1)
    h, w = arr.shape
    y0 = np.clip(np.arange(h) - radius, 0, h)
    y1 = np.clip(np.arange(h) + radius + 1, 0, h)
    x0 = np.clip(np.arange(w) - radius, 0, w)
    x1 = np.clip(np.arange(w) + radius + 1, 0, w)
    total = (integral[y1][:, x1] - integral[y0][:, x1]
             - integral[y1][:, x0] + integral[y0][:, x0])
    area = (y1 - y0)[:, None] * (x1 - x0)[None, :]
    return total / np.maximum(area, 1)


def binarize_adaptive(gray: np.ndarray, block: Optional[int] = None,
                      offset: float = 7.0, invert: bool = False) -> np.ndarray:
    """局部均值自适应二值化，适合阴影/渐变/低对比场景。"""
    h, w = gray.shape
    if block is None:
        block = max(15, min(h, w) // 12)
        if block % 2 == 0:
            block += 1
    radius = max(3, block // 2)
    mean = _box_mean(gray, radius)
    black = gray.astype(np.float64) < (mean - offset)
    return ~black if invert else black


def binarize_sauvola(gray: np.ndarray, block: Optional[int] = None, k: float = 0.2,
                     invert: bool = False) -> np.ndarray:
    """局部均值+标准差阈值，强化阴影与低对比条纹。"""
    h, w = gray.shape
    if block is None:
        block = max(15, min(h, w) // 10)
        if block % 2 == 0:
            block += 1
    radius = max(3, block // 2)
    g = gray.astype(np.float64)
    mean = _box_mean(g, radius)
    mean_sq = _box_mean(g * g, radius)
    std = np.sqrt(np.maximum(mean_sq - mean * mean, 0.0))
    thresh = mean * (1.0 + k * (std / 128.0 - 1.0))
    black = g < thresh
    return ~black if invert else black


def fit_homography(src: Sequence[tuple[float, float]],
                   dst: Sequence[tuple[float, float]]) -> Optional[np.ndarray]:
    """求 3×3 单应矩阵，使 dst = H * src（齐次坐标）。"""
    if len(src) < 4 or len(src) != len(dst):
        return None
    a = []
    b = []
    for (x, y), (u, v) in zip(src, dst):
        a.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        b.append(u)
        a.append([0, 0, 0, x, y, 1, -v * x, -v * y])
        b.append(v)
    try:
        h = np.linalg.solve(np.asarray(a, dtype=np.float64), np.asarray(b, dtype=np.float64))
    except np.linalg.LinAlgError:
        return None
    if not np.all(np.isfinite(h)):
        return None
    return np.array([[h[0], h[1], h[2]],
                     [h[3], h[4], h[5]],
                     [h[6], h[7], 1.0]], dtype=np.float64)


def project_points(h: np.ndarray, pts: np.ndarray) -> np.ndarray:
    """将 (N,2) 点集通过 3×3 单应矩阵投影。"""
    pts = np.asarray(pts, dtype=np.float64)
    ones = np.ones((pts.shape[0], 1), dtype=np.float64)
    hom = np.hstack([pts, ones]) @ h.T
    w = hom[:, 2:3]
    w = np.where(np.abs(w) < 1e-12, 1e-12, w)
    return hom[:, :2] / w


def sample_bilinear(gray: np.ndarray, xs: np.ndarray, ys: np.ndarray) -> np.ndarray:
    """双线性采样，越界处返回 255（白）。"""
    h, w = gray.shape
    xs = np.asarray(xs, dtype=np.float64)
    ys = np.asarray(ys, dtype=np.float64)
    valid = (xs >= 0) & (xs <= w - 1) & (ys >= 0) & (ys <= h - 1)
    x0 = np.floor(np.clip(xs, 0, w - 1)).astype(np.int32)
    y0 = np.floor(np.clip(ys, 0, h - 1)).astype(np.int32)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    fx = xs - x0
    fy = ys - y0
    g = gray.astype(np.float64)
    v = (g[y0, x0] * (1 - fx) * (1 - fy) + g[y0, x1] * fx * (1 - fy)
         + g[y1, x0] * (1 - fx) * fy + g[y1, x1] * fx * fy)
    v = np.where(valid, v, 255.0)
    return v


def polygon_iou(a: Sequence[tuple[float, float]], b: Sequence[tuple[float, float]]) -> float:
    """用轴对齐外接框近似计算两个四边形的 IoU，用于多码去重。"""
    def bbox(poly):
        xs = [p[0] for p in poly]
        ys = [p[1] for p in poly]
        return min(xs), min(ys), max(xs), max(ys)
    ax0, ay0, ax1, ay1 = bbox(a)
    bx0, by0, bx1, by1 = bbox(b)
    iw = max(0.0, min(ax1, bx1) - max(ax0, bx0))
    ih = max(0.0, min(ay1, by1) - max(ay0, by0))
    inter = iw * ih
    ua = max(1e-9, (ax1 - ax0) * (ay1 - ay0) + (bx1 - bx0) * (by1 - by0) - inter)
    return inter / ua


def rotate_gray_90(gray: np.ndarray, k: int = 1) -> np.ndarray:
    return np.ascontiguousarray(np.rot90(gray, k))
