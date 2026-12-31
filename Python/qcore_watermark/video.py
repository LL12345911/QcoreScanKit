# -*- coding: utf-8 -*-
"""视频水印（Python 侧封装，依赖本机 ffmpeg/ffprobe）：逐帧盲水印嵌入 + 多帧投票提取。

流程：
- 嵌入：ffmpeg 抽帧（无损 PNG）→ 逐帧调用 blind.embed_image（与静态图同一套位流）→
  libx264 重新编码（yuv420p，crf 18），如原视频含音轨则直接拷贝音轨。
- 提取：ffmpeg 抽帧 → 逐帧 blind.extract → 多帧投票（返回得票最多且最早出现的帧结果）。

说明：H.264 重编码（4:2:0 色度抽样）会削弱 chroma 通道信号，亮度通道保持不变；
建议使用盲水印算法并在需要时开启 frame_ecc（v3 RS 帧）。
"""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path
from typing import Callable, Optional, Sequence

from PIL import Image

from . import blind
from ._ffmpeg import resolve_ffmpeg_tool, tool_available
from .animated import AnimatedExtractResult
from .errors import BlindWatermarkOptions, ERR_INVALID_ARGUMENT, QCWatermarkError

__all__ = ["VideoInfo", "is_ffmpeg_available", "probe_video", "embed_video", "extract_video"]


@dataclass
class VideoInfo:
    width: int
    height: int
    fps: Fraction
    n_frames: int
    duration: float
    has_audio: bool


def is_ffmpeg_available(ffmpeg: str = "ffmpeg", ffprobe: str = "ffprobe") -> bool:
    """检查是否同时具备 ffmpeg 与 ffprobe（含随应用打包的二进制）。"""
    ff = resolve_ffmpeg_tool(ffmpeg, "ffmpeg")
    fp = resolve_ffmpeg_tool(ffprobe, "ffprobe")
    return bool(tool_available(ff) and tool_available(fp))


def _run(cmd: Sequence[str]) -> subprocess.CompletedProcess:
    proc = subprocess.run(list(cmd), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        tail = (proc.stderr or "").strip().splitlines()[-3:]
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "ffmpeg 执行失败：" + " / ".join(tail))
    return proc


def probe_video(path, ffprobe: str = "ffprobe") -> VideoInfo:
    """读取视频分辨率、帧率、帧数、时长与是否含音轨。"""
    ffprobe = resolve_ffmpeg_tool(ffprobe, "ffprobe")
    if not tool_available(ffprobe):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "未找到 ffprobe，请先安装 ffmpeg。")
    cmd = [
        ffprobe, "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height,avg_frame_rate,r_frame_rate,nb_frames,duration",
        "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1", str(path),
    ]
    out = _run(cmd).stdout
    vals = {}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            vals[k.strip()] = v.strip()
    width = int(vals.get("width", 0) or 0)
    height = int(vals.get("height", 0) or 0)
    fps_text = vals.get("avg_frame_rate", "0/0")
    try:
        fps = Fraction(fps_text)
    except (ValueError, ZeroDivisionError):
        fps = Fraction(0)
    if fps <= 0:
        try:
            fps = Fraction(vals.get("r_frame_rate", "25/1"))
        except (ValueError, ZeroDivisionError):
            fps = Fraction(25, 1)
    duration_text = vals.get("duration") or vals.get("format_duration") or "0"
    try:
        duration = float(duration_text)
    except ValueError:
        duration = 0.0
    nb = vals.get("nb_frames")
    try:
        n_frames = int(nb) if nb and nb != "N/A" else int(round(duration * float(fps)))
    except ValueError:
        n_frames = int(round(duration * float(fps)))
    # 音频流探测
    audio_cmd = [
        ffprobe, "-v", "error", "-select_streams", "a",
        "-show_entries", "stream=index", "-of", "csv=p=0", str(path),
    ]
    has_audio = bool(_run(audio_cmd).stdout.strip())
    return VideoInfo(width=width, height=height, fps=fps, n_frames=n_frames,
                     duration=duration, has_audio=has_audio)


def _extract_frames(path, frames_dir: Path, ffmpeg: str) -> list[Path]:
    pattern = str(frames_dir / "%06d.png")
    _run([ffmpeg, "-y", "-v", "error", "-i", str(path), "-fps_mode", "passthrough",
          "-pix_fmt", "rgb24", pattern])
    return sorted(frames_dir.glob("*.png"))


def _save_png(image: Image.Image, path: Path) -> None:
    image.convert("RGB").save(path, format="PNG")


def embed_video(input_path, output_path, payload: str, opts: Optional[BlindWatermarkOptions] = None,
                progress: Optional[Callable[[int, int], None]] = None,
                ffmpeg: str = "ffmpeg", ffprobe: str = "ffprobe",
                crf: int = 18, preset: str = "medium") -> VideoInfo:
    """给视频逐帧嵌入盲水印并重新编码输出；返回输出视频信息。

    opts 默认 BlindWatermarkOptions(visibility_optimized=True)；建议同时设置 frame_ecc=True。
    """
    if not is_ffmpeg_available(ffmpeg, ffprobe):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "未找到 ffmpeg/ffprobe，请先安装 ffmpeg。")
    ffmpeg = resolve_ffmpeg_tool(ffmpeg, "ffmpeg")
    ffprobe = resolve_ffmpeg_tool(ffprobe, "ffprobe")
    info = probe_video(input_path, ffprobe)
    resolved = opts if opts is not None else BlindWatermarkOptions(visibility_optimized=True)
    with tempfile.TemporaryDirectory(prefix="qcore_wm_video_") as tmp:
        tmp_dir = Path(tmp)
        src_dir = tmp_dir / "src"
        out_dir = tmp_dir / "out"
        src_dir.mkdir()
        out_dir.mkdir()
        frames = _extract_frames(input_path, src_dir, ffmpeg)
        if not frames:
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, "视频水印失败：未能从输入视频抽取到帧。")
        total = len(frames)
        for i, frame_path in enumerate(frames):
            frame = Image.open(frame_path).convert("RGBA")
            embedded = blind.embed_image(frame, payload, resolved)
            _save_png(embedded, out_dir / frame_path.name)
            if progress:
                progress(i + 1, total)
        fps = info.fps if info.fps > 0 else Fraction(25, 1)
        cmd = [ffmpeg, "-y", "-v", "error", "-framerate", str(fps),
               "-i", str(out_dir / "%06d.png")]
        if info.has_audio:
            cmd += ["-i", str(input_path), "-map", "0:v:0", "-map", "1:a:0"]
        cmd += ["-c:v", "libx264", "-preset", preset, "-crf", str(crf), "-pix_fmt", "yuv420p"]
        if info.has_audio:
            cmd += ["-c:a", "copy", "-shortest"]
        cmd += [str(output_path)]
        _run(cmd)
    return probe_video(output_path, ffprobe)


def extract_video(input_path, opts: Optional[BlindWatermarkOptions] = None,
                  progress: Optional[Callable[[int, int], None]] = None,
                  ffmpeg: str = "ffmpeg", ffprobe: str = "ffprobe",
                  max_frames: int = 0) -> Optional[AnimatedExtractResult]:
    """逐帧提取视频水印并投票；max_frames>0 时仅抽取均匀分布的前 max_frames 帧内的采样。

    全部帧失败返回 None；否则返回得票最多的文本（matched_frames 为命中的帧序号，0 起）。
    """
    if not is_ffmpeg_available(ffmpeg, ffprobe):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "未找到 ffmpeg/ffprobe，请先安装 ffmpeg。")
    ffmpeg = resolve_ffmpeg_tool(ffmpeg, "ffmpeg")
    resolved = opts if opts is not None else BlindWatermarkOptions(visibility_optimized=True)
    with tempfile.TemporaryDirectory(prefix="qcore_wm_video_") as tmp:
        frames_dir = Path(tmp)
        frames = _extract_frames(input_path, frames_dir, ffmpeg)
        if not frames:
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, "视频水印失败：未能从输入视频抽取到帧。")
        total = len(frames)
        indices = list(range(total))
        if max_frames and max_frames > 0 and total > max_frames:
            step = total / float(max_frames)
            indices = sorted({min(total - 1, int(i * step)) for i in range(max_frames)})
        results = []
        for order, idx in enumerate(indices):
            frame = Image.open(frames[idx]).convert("RGBA")
            result = blind.extract(frame, resolved)
            if result is not None and result.text:
                results.append((idx, result))
            if progress:
                progress(order + 1, len(indices))
        if not results:
            return None
        votes = {}
        for _idx, result in results:
            votes[result.text] = votes.get(result.text, 0) + 1
        winner = max(votes, key=lambda t: (votes[t], -min(i for i, r in results if r.text == t)))
        matched = tuple(i for i, r in results if r.text == winner)
        first = next(r for _i, r in results if r.text == winner)
        return AnimatedExtractResult(text=winner, frame_index=matched[0], votes=votes[winner],
                                     total_frames=len(indices), frame_bits=first.frame_bits,
                                     matched_frames=matched)