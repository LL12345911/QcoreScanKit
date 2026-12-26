"""图像读取、保存与像素级重采样工具（与 iOS CoreGraphics 路径保持一致）。"""

from __future__ import annotations

import io
import os
from typing import Optional, Tuple, Union

import numpy as np
from PIL import Image, ImageOps

ImageLike = Union[str, os.PathLike, bytes, Image.Image, np.ndarray]


def _to_uint8_array(image: Image.Image) -> np.ndarray:
    """转换为 RGBA8 并将透明区域按白底合成（alpha=255）。"""
    if image.mode in ("RGBA", "LA") or (image.mode == "P" and "transparency" in image.info):
        rgba = image.convert("RGBA")
        arr = np.asarray(rgba, dtype=np.float64)
        alpha = arr[:, :, 3:4] / 255.0
        rgb = arr[:, :, :3] * alpha + 255.0 * (1.0 - alpha)
        out = np.empty((arr.shape[0], arr.shape[1], 4), dtype=np.uint8)
        # CoreGraphics 预乘合成后写入 RGBA 缓冲：四舍五入到最近整数
        out[:, :, :3] = np.clip(np.floor(rgb + 0.5), 0, 255).astype(np.uint8)
        out[:, :, 3] = 255
        return out
    rgb_img = image.convert("RGB")
    arr = np.asarray(rgb_img, dtype=np.uint8)
    out = np.empty((arr.shape[0], arr.shape[1], 4), dtype=np.uint8)
    out[:, :, :3] = arr
    out[:, :, 3] = 255
    return out


def load_image(source: ImageLike) -> np.ndarray:
    """读取图片为 H×W×4 RGBA8（透明区域白底合成，应用 EXIF 方向）。"""
    if isinstance(source, np.ndarray):
        arr = source
        if arr.ndim == 2:
            arr = np.stack([arr, arr, arr], axis=-1)
        if arr.shape[2] == 3:
            alpha = np.full(arr.shape[:2] + (1,), 255, dtype=arr.dtype)
            arr = np.concatenate([arr, alpha], axis=-1)
        if arr.dtype != np.uint8:
            arr = np.clip(np.rint(arr), 0, 255).astype(np.uint8)
        if np.any(arr[:, :, 3] != 255):
            f = arr.astype(np.float64)
            a = f[:, :, 3:4] / 255.0
            rgb = f[:, :, :3] * a + 255.0 * (1.0 - a)
            out = np.empty_like(arr)
            out[:, :, :3] = np.clip(np.floor(rgb + 0.5), 0, 255).astype(np.uint8)
            out[:, :, 3] = 255
            return out
        return arr
    if isinstance(source, (bytes, bytearray, memoryview)):
        img = Image.open(io.BytesIO(bytes(source)))
        img = ImageOps.exif_transpose(img)
        return _to_uint8_array(img)
    if isinstance(source, Image.Image):
        img = ImageOps.exif_transpose(source)
        return _to_uint8_array(img)
    img = Image.open(os.fspath(source))
    img = ImageOps.exif_transpose(img)
    return _to_uint8_array(img)


def load_gray_float(source: ImageLike) -> np.ndarray:
    """读取为 0..255 float32 灰度图（透明区域白底合成，用于恢复模块）。"""
    rgba = load_image(source).astype(np.float64)
    gray = 0.299 * rgba[:, :, 0] + 0.587 * rgba[:, :, 1] + 0.114 * rgba[:, :, 2]
    return gray.astype(np.float32)


def load_gray_u8(source: ImageLike) -> np.ndarray:
    rgba = load_image(source).astype(np.float64)
    gray = 0.299 * rgba[:, :, 0] + 0.587 * rgba[:, :, 1] + 0.114 * rgba[:, :, 2]
    return np.clip(np.floor(gray + 0.5), 0, 255).astype(np.uint8)


def create_image(pixels: np.ndarray) -> Image.Image:
    """由 RGBA8 像素缓冲区创建 Pillow 图像。"""
    if pixels.dtype != np.uint8:
        pixels = np.clip(np.rint(pixels), 0, 255).astype(np.uint8)
    return Image.fromarray(pixels, mode="RGBA")


def create_gray_image(pixels: np.ndarray) -> Image.Image:
    if pixels.dtype != np.uint8:
        pixels = np.clip(np.rint(pixels), 0, 255).astype(np.uint8)
    return Image.fromarray(pixels, mode="L")


def encode_image(image: Image.Image, type_identifier: str = "public.png", quality: float = 1.0) -> bytes:
    """编码为 PNG 或 JPEG（对应 QCBlindWatermarkEncodeImageData）。"""
    buf = io.BytesIO()
    if type_identifier == "public.png":
        image.save(buf, format="PNG")
    elif type_identifier == "public.jpeg":
        q = quality if isinstance(quality, (int, float)) and np.isfinite(quality) else 0.9
        q = max(0.0, min(1.0, float(q)))
        image.convert("RGB").save(buf, format="JPEG", quality=int(round(q * 100)))
    else:
        raise ValueError("仅支持 public.png 与 public.jpeg")
    return buf.getvalue()


def save_image(image: Image.Image, file_path: str, quality: float = 1.0) -> None:
    ext = os.path.splitext(file_path)[1].lower()
    if ext in (".jpg", ".jpeg"):
        data = encode_image(image, "public.jpeg", quality)
    else:
        data = encode_image(image, "public.png", 1.0)
    with open(file_path, "wb") as f:
        f.write(data)


def save_png(image: Image.Image, file_path: str) -> None:
    with open(file_path, "wb") as f:
        f.write(encode_image(image, "public.png", 1.0))


def rotate_quarter_rgba(src: np.ndarray, quarter_turns: int) -> np.ndarray:
    """顺时针 90° 倍数整像素旋转（对应 QCWatermarkRotateRGBA）。"""
    turns = quarter_turns % 4
    if turns == 0:
        return src.copy()
    if turns == 1:
        return np.ascontiguousarray(np.rot90(src, k=-1, axes=(0, 1)))
    if turns == 2:
        return np.ascontiguousarray(np.rot90(src, k=2, axes=(0, 1)))
    return np.ascontiguousarray(np.rot90(src, k=1, axes=(0, 1)))


def resize_rgba_bilinear(src: np.ndarray, dst_width: int, dst_height: int) -> np.ndarray:
    """双线性缩放 RGBA8，映射与 QCWatermarkResampleRGBA / QCBlindAttackResizeRGBA 一致。

    注意：QCWatermarkResampleRGBA 将透明通道也按双线性插值，而攻击工具只插值 RGB 并置 alpha=255。
    这里按通用版本插值 RGB 并置 alpha=255；水印图像均为不透明 alpha=255 时两者完全一致。
    """
    src_h, src_w = src.shape[:2]
    dst = np.empty((dst_height, dst_width, 4), dtype=np.uint8)
    scale_x = src_w / float(dst_width) if dst_width > 0 else 1.0
    scale_y = src_h / float(dst_height) if dst_height > 0 else 1.0
    fy = (np.arange(dst_height, dtype=np.float64) + 0.5) * scale_y - 0.5
    fx = (np.arange(dst_width, dtype=np.float64) + 0.5) * scale_x - 0.5
    fy_clamped = np.clip(fy, 0.0, float(src_h - 1))
    fx_clamped = np.clip(fx, 0.0, float(src_w - 1))
    y0 = np.floor(fy_clamped).astype(np.int64)
    x0 = np.floor(fx_clamped).astype(np.int64)
    y1 = np.minimum(y0 + 1, src_h - 1)
    x1 = np.minimum(x0 + 1, src_w - 1)
    wy = fy_clamped - y0
    wx = fx_clamped - x0
    # 对应 C 版 y0=floor(sy)，sy<0 时 y0=-1 被修正为 0 且 fy 置 0；上述 clamp 等价
    p00 = src[y0[:, None], x0[None, :]].astype(np.float64)
    p01 = src[y0[:, None], x1[None, :]].astype(np.float64)
    p10 = src[y1[:, None], x0[None, :]].astype(np.float64)
    p11 = src[y1[:, None], x1[None, :]].astype(np.float64)
    top = p00 * (1.0 - wx[None, :, None]) + p01 * wx[None, :, None]
    bottom = p10 * (1.0 - wx[None, :, None]) + p11 * wx[None, :, None]
    value = top * (1.0 - wy[:, None, None]) + bottom * wy[:, None, None]
    dst[:, :, :3] = np.clip(np.floor(value[:, :, :3] + 0.5), 0, 255).astype(np.uint8)
    dst[:, :, 3] = 255
    return dst


def resize_gray_area(src: np.ndarray, dst_width: int, dst_height: int) -> np.ndarray:
    """区域平均缩放 float 灰度（用于恢复模块粗匹配）。"""
    src_h, src_w = src.shape
    if dst_width <= 0 or dst_height <= 0:
        return np.zeros((max(dst_height, 0), max(dst_width, 0)), dtype=np.float32)
    if src_w == dst_width and src_h == dst_height:
        return src.astype(np.float32, copy=True)
    # 使用 Pillow 浮点图像做 BOX 重采样，保持与区域平均一致
    img = Image.fromarray(src.astype(np.float32), mode="F")
    resized = img.resize((dst_width, dst_height), resample=Image.Resampling.BOX)
    return np.asarray(resized, dtype=np.float32)