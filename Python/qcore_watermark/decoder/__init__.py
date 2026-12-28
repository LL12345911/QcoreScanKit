"""Python 条码解码公共入口。

统一封装 QR、一维码、Data Matrix、Aztec、PDF417、MaxiCode 的检测与解码，
提供与 iOS `QCDecode` 对齐的 `decode` / `decode_all` 公共 API。

示例：
    from qcore_watermark.decoder import decode
    results = decode("TestImages/QR/01_clean.png")
    for item in results:
        print(item.symbology, item.text)
"""

from __future__ import annotations

from typing import Iterable, Optional

from .common import (
    ALL_SYMBOLOGIES, SYMBOLOGY_ALIASES, BarcodeResult, DecodeError, DecodeOptions,
    normalize_symbologies, load_gray, load_rgb,
)
from .qr_detector import decode_qr, decode_qr_all
from .oned import decode_oned
from .datamatrix import decode_datamatrix
from .aztec import decode_aztec
from .pdf417 import decode_pdf417
from .maxicode import decode_maxicode, decode_maxicode_matrix

__all__ = [
    "DecodeOptions", "BarcodeResult", "DecodeError",
    "decode", "decode_all",
    "decode_qr", "decode_qr_all", "decode_oned", "decode_1d",
    "decode_datamatrix", "decode_aztec", "decode_pdf417", "decode_maxicode",
    "decode_2d", "load_gray", "load_rgb", "normalize_symbologies",
]

# 兼容旧私有名称：码制别名与规范化统一在 common.py 维护。
_SYMBOLOGY_ALIASES = SYMBOLOGY_ALIASES
_ALL = ALL_SYMBOLOGIES


def _normalize_symbologies(symbologies) -> list[str]:
    return normalize_symbologies(symbologies)


def _merge_results(results: Iterable[BarcodeResult], max_results: int = 0) -> list[BarcodeResult]:
    merged: list[BarcodeResult] = []
    seen: dict[tuple, BarcodeResult] = {}
    for item in results:
        key = (item.symbology.upper(), item.text)
        prev = seen.get(key)
        if prev is None:
            seen[key] = item
            merged.append(item)
        elif item.corrections < prev.corrections:
            # 相同码值保留纠错更少（更可靠）的结果
            idx = merged.index(prev)
            merged[idx] = item
            seen[key] = item
    if max_results and max_results > 0:
        merged = merged[:max_results]
    return merged


def decode(image, options: Optional[DecodeOptions] = None,
           symbologies: Optional[Iterable[str] | str] = None) -> list[BarcodeResult]:
    """检测并解码图片中的全部条码，返回 BarcodeResult 列表。

    Args:
        image: 路径、PIL.Image 或 numpy 数组。
        options: 解码选项（effort/multi/enabled_types 等）。
        symbologies: 可选码制过滤，如 "qr"、"1d"、"datamatrix"、"aztec"、
            "pdf417"、"maxicode"、"2d" 或列表；默认全部码制。
    """
    opts = options or DecodeOptions()
    enabled = symbologies if symbologies is not None else opts.enabled_types
    types = _normalize_symbologies(enabled)
    gray = load_gray(image)
    if gray.size == 0:
        return []
    results: list[BarcodeResult] = []
    # 多码模式：各子解码器收集全部结果，统一交由合并逻辑处理 max_results；
    # 单码模式：按码制顺序尽早返回第一条结果，避免整图多码搜索浪费耗时。
    from dataclasses import replace
    if opts.multi:
        sub_opts = replace(opts, multi=True, max_results=0, enabled_types=None)
    else:
        sub_opts = replace(opts, multi=False, enabled_types=None)
    for kind in types:
        try:
            if kind == "qr":
                # QR 彩色通道反光回退需要原始 RGB 信息，不能提前降成灰度。
                got = decode_qr_all(image, sub_opts, multi=bool(sub_opts.multi))
            elif kind == "1d":
                got = decode_oned(gray, sub_opts)
            elif kind == "datamatrix":
                got = decode_datamatrix(gray, sub_opts)
            elif kind == "aztec":
                got = decode_aztec(gray, sub_opts)
            elif kind == "pdf417":
                got = decode_pdf417(gray, sub_opts)
            elif kind == "maxicode":
                got = decode_maxicode(gray, sub_opts)
            else:
                got = []
        except Exception:
            continue
        results.extend(got)
        if results and not opts.multi:
            break
    limit = opts.max_results if opts.multi else 1
    return _merge_results(results, limit)


decode_all = decode


def decode_1d(image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    """仅解码一维码。"""
    return decode(image, options, symbologies="1d")


def decode_2d(image, options: Optional[DecodeOptions] = None) -> list[BarcodeResult]:
    """仅解码二维矩阵/堆叠码（Data Matrix / Aztec / PDF417 / MaxiCode）。"""
    return decode(image, options, symbologies="2d")
