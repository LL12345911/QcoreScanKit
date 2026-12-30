# -*- coding: utf-8 -*-
"""GIF 动图水印（Python 侧封装）：逐帧嵌入盲水印固定帧，提取时逐帧尝试并投票。

- 嵌入：把每一帧转为 RGBA 后调用 blind.embed_image（与静态图同一套位流，iOS 端可直接提取任意单帧）；
  再用 GIF 重新编码（256 色调色板，disposal=2，保留原帧时长与 loop）。
- 提取：逐帧调用 blind.extract，统计各帧提取出的文本票数，返回得票最多且最先出现的帧结果。
- GIF 调色板量化会削弱水印信号，建议嵌入时开启 BlindWatermarkOptions.frame_ecc（v3 RS 帧）提升容错。
"""
from __future__ import annotations

import io
from dataclasses import dataclass
from typing import Callable, List, Optional, Tuple

from PIL import Image

from . import blind
from .errors import BlindWatermarkOptions, ERR_INVALID_ARGUMENT, QCWatermarkError

__all__ = ["AnimatedExtractResult", "is_animated", "embed_animated", "extract_animated"]


def is_animated(image) -> bool:
    """判断 PIL 图像是否为多帧动图。"""
    return bool(getattr(image, "is_animated", False)) and int(getattr(image, "n_frames", 1)) > 1


@dataclass
class AnimatedExtractResult:
    """动图水印提取结果。"""
    text: str
    frame_index: int
    votes: int
    total_frames: int
    frame_bits: int
    matched_frames: Tuple[int, ...] = ()


def _load_frames(source) -> Tuple[List[Image.Image], List[int], int]:
    """读取全部 RGBA 帧、每帧时长（毫秒）与循环次数。"""
    if isinstance(source, Image.Image):
        img = source
    elif isinstance(source, (bytes, bytearray, memoryview)):
        img = Image.open(io.BytesIO(bytes(source)))
    else:
        img = Image.open(source)
    frames: List[Image.Image] = []
    durations: List[int] = []
    n_frames = int(getattr(img, "n_frames", 1))
    for i in range(n_frames):
        img.seek(i)
        frames.append(img.convert("RGBA").copy())
        try:
            durations.append(max(1, int(img.info.get("duration", 100) or 100)))
        except (TypeError, ValueError):
            durations.append(100)
    try:
        loop = int(img.info.get("loop", 0) or 0)
    except (TypeError, ValueError):
        loop = 0
    return frames, durations, loop


def embed_animated(image, payload: str, opts: Optional[BlindWatermarkOptions] = None,
                   progress: Optional[Callable[[int, int], None]] = None,
                   duration: Optional[int] = None) -> Image.Image:
    """对 GIF 动图逐帧嵌入盲水印固定帧，返回重新编码后的动图（PIL Image，仍可继续 seek 逐帧访问）。

    Args:
        image: GIF 文件路径、bytes 或已打开的 PIL Image。
        payload: 载荷文本（开启 frame_ecc 时 UTF-8 编码后不超过 44 字节，否则不超过 58 字节）。
        opts: 盲水印选项；默认 visibility_optimized=True（上传链路同款）。GIF 重编码建议同时设 frame_ecc=True。
        progress: 可选进度回调 (已处理帧数, 总帧数)。
        duration: 覆盖每帧时长（毫秒）；None 保留原 GIF 帧时长。
    """
    frames, durations, loop = _load_frames(image)
    if len(frames) < 2:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "动图水印生成失败：输入不是多帧 GIF 动图。")
    resolved = opts if opts is not None else BlindWatermarkOptions(visibility_optimized=True)
    out_rgb: List[Image.Image] = []
    for i, frame in enumerate(frames):
        embedded = blind.embed_image(frame, payload, resolved)
        out_rgb.append(embedded.convert("RGB"))
        if progress:
            progress(i + 1, len(frames))
    seq_durations = [int(duration)] * len(frames) if duration else durations
    buf = io.BytesIO()
    out_rgb[0].save(buf, format="GIF", save_all=True, append_images=out_rgb[1:],
                    duration=seq_durations, loop=loop, disposal=2, optimize=False)
    return Image.open(io.BytesIO(buf.getvalue()))


def extract_animated(image, opts: Optional[BlindWatermarkOptions] = None,
                     progress: Optional[Callable[[int, int], None]] = None) -> Optional[AnimatedExtractResult]:
    """逐帧提取盲水印并投票，返回得票最多的文本；全部帧失败返回 None。"""
    frames, _durations, _loop = _load_frames(image)
    resolved = opts if opts is not None else BlindWatermarkOptions(visibility_optimized=True)
    results: List[Tuple[int, blind.BlindWatermarkResult]] = []
    for i, frame in enumerate(frames):
        result = blind.extract(frame, resolved)
        if result is not None and result.text:
            results.append((i, result))
        if progress:
            progress(i + 1, len(frames))
    if not results:
        return None
    votes = {}
    for _idx, result in results:
        votes[result.text] = votes.get(result.text, 0) + 1
    winner = max(votes, key=lambda text: (votes[text], -min(i for i, r in results if r.text == text)))
    matched = tuple(i for i, r in results if r.text == winner)
    first = next((r for i, r in results if r.text == winner), results[0][1])
    return AnimatedExtractResult(text=winner, frame_index=matched[0], votes=votes[winner],
                                 total_frames=len(frames), frame_bits=first.frame_bits,
                                 matched_frames=matched)