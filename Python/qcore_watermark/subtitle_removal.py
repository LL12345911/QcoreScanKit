"""硬字幕 / 局部遮挡文字移除（ROI 掩码修复，P1 + P2）。

P1：按区域掩码只修复指定 ROI，掩码外像素保持原样；视频通过 ffmpeg rawvideo
管道流式解码/编码（中间帧不落盘），并保留原分辨率、帧率与音轨。
P2：修复后端策略化：
    - ``classical``：默认纯 NumPy 多尺度 push-pull 修复，零新增依赖；
    - ``opencv``：可选懒加载 cv2.inpaint（TELEA）；
    - ``external``：外部命令适配器（帧/掩码/输出三张 PNG 路径契约）。

本模块为独立新增能力，默认不接入现有图像/视频水印链路，需显式设置
``SubtitleRemovalOptions(enabled=True)`` 才会执行。
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional, Protocol, runtime_checkable

import numpy as np
from PIL import Image, ImageFilter

from ._ffmpeg import resolve_ffmpeg_tool
from .errors import ERR_CANCELLED, ERR_IMAGE_WRITE, ERR_INVALID_ARGUMENT, QCWatermarkError
from .video import is_ffmpeg_available, probe_video

__all__ = [
    "RegionMask",
    "SubtitleRemovalOptions",
    "SubtitleRemovalResult",
    "InpaintStrategy",
    "ClassicalInpaintStrategy",
    "OpenCVInpaintStrategy",
    "ExternalAIInpaintStrategy",
    "SubtitleDetector",
    "ExternalSubtitleDetector",
    "build_region_mask",
    "get_inpaint_strategy",
    "get_subtitle_detector",
    "remove_subtitle_image",
    "remove_subtitle_video",
]


@dataclass(frozen=True)
class RegionMask:
    """需要修复的矩形区域（像素坐标，左上角 x/y 与宽高）。"""

    x: int
    y: int
    width: int
    height: int

    def __post_init__(self) -> None:
        if not all(isinstance(v, int) and not isinstance(v, bool)
                   for v in (self.x, self.y, self.width, self.height)):
            raise ValueError("RegionMask 坐标与宽高必须是整数")
        if self.x < 0 or self.y < 0:
            raise ValueError("RegionMask 坐标不能为负")
        if self.width <= 0 or self.height <= 0:
            raise ValueError("RegionMask 宽高必须大于 0")


@dataclass(frozen=True)
class SubtitleRemovalOptions:
    """字幕移除选项；enabled 默认 False，不改变现有任何处理链路。"""

    enabled: bool = False
    regions: tuple[RegionMask, ...] = ()
    mask_dilate: int = 4
    inpaint_backend: str = "classical"
    inpaint_command: tuple[str, ...] = ()
    inpaint_radius: int = 3
    detect_backend: str = "none"
    detect_command: tuple[str, ...] = ()
    sample_step: int | str = "auto"
    scene_cut_threshold: float = 0.35
    crf: int = 18
    preset: str = "medium"
    preserve_audio: bool = True
    timeout_seconds: float = 0.0
    ffmpeg: str = "ffmpeg"
    ffprobe: str = "ffprobe"


@dataclass(frozen=True)
class SubtitleRemovalResult:
    output_path: str
    frames_processed: int
    regions_used: tuple[RegionMask, ...]
    detection_calls: int = 0


@runtime_checkable
class SubtitleDetector(Protocol):
    """字幕/文字区域检测器协议（P3：可选外部适配器 + 时间采样复用）。"""

    name: str

    def detect(self, frame_rgb: np.ndarray,
               regions: tuple[RegionMask, ...]) -> list[RegionMask]:
        ...


@runtime_checkable
class InpaintStrategy(Protocol):
    name: str

    def inpaint(self, frame_rgb: np.ndarray, mask: np.ndarray) -> np.ndarray:
        ...


def _resize_bilinear(arr: np.ndarray, dw: int, dh: int) -> np.ndarray:
    h, w = arr.shape[:2]
    ys = (np.arange(dh, dtype=np.float32) + 0.5) * (h / float(dh)) - 0.5
    xs = (np.arange(dw, dtype=np.float32) + 0.5) * (w / float(dw)) - 0.5
    ys = np.clip(ys, 0.0, float(h - 1))
    xs = np.clip(xs, 0.0, float(w - 1))
    y0 = np.floor(ys).astype(np.int32)
    x0 = np.floor(xs).astype(np.int32)
    y1 = np.minimum(y0 + 1, h - 1)
    x1 = np.minimum(x0 + 1, w - 1)
    wy = (ys - y0).astype(np.float32)
    wx = (xs - x0).astype(np.float32)
    if arr.ndim == 3:
        wy = wy[:, None, None]
        wx = wx[None, :, None]
    else:
        wy = wy[:, None]
        wx = wx[None, :]
    top = arr[y0[:, None], x0[None, :]] * (1.0 - wx) + arr[y0[:, None], x1[None, :]] * wx
    bottom = arr[y1[:, None], x0[None, :]] * (1.0 - wx) + arr[y1[:, None], x1[None, :]] * wx
    return (top * (1.0 - wy) + bottom * wy).astype(np.float32)


def _push_pull_fill(rgb: np.ndarray, hole: np.ndarray) -> np.ndarray:
    """多尺度 push-pull 插值填充；rgb float32 HxWx3，hole bool True=待修复。"""
    known = rgb[~hole]
    if known.size == 0:
        return rgb.copy()
    fallback = known.reshape(-1, 3).mean(axis=0).astype(np.float32)
    valid = (~hole).astype(np.float32)
    levels: list[tuple[np.ndarray, np.ndarray]] = []
    cur_rgb = rgb * valid[..., None]
    cur_w = valid
    while True:
        levels.append((cur_rgb.copy(), cur_w.copy()))
        hh, ww = cur_w.shape
        if min(hh, ww) <= 4:
            break
        if hh % 2 or ww % 2:
            p_rgb = np.pad(cur_rgb, ((0, hh % 2), (0, ww % 2), (0, 0)))
            p_w = np.pad(cur_w, ((0, hh % 2), (0, ww % 2)))
        else:
            p_rgb, p_w = cur_rgb, cur_w
        cur_rgb = (p_rgb[0::2, 0::2] + p_rgb[1::2, 0::2]
                   + p_rgb[0::2, 1::2] + p_rgb[1::2, 1::2])
        cur_w = (p_w[0::2, 0::2] + p_w[1::2, 0::2]
                 + p_w[0::2, 1::2] + p_w[1::2, 1::2])
    coarse_rgb, coarse_w = levels[-1]
    w3 = coarse_w[..., None]
    coarse = np.where(w3 > 1e-6, coarse_rgb / np.maximum(w3, 1e-6), fallback)
    for level_rgb, level_w in reversed(levels[:-1]):
        lh, lw = level_w.shape
        up = _resize_bilinear(coarse, lw, lh)
        w3 = level_w[..., None]
        local = np.where(w3 > 1e-6, level_rgb / np.maximum(w3, 1e-6), up)
        alpha = np.clip(level_w, 0.0, 1.0)[..., None]
        coarse = local * alpha + up * (1.0 - alpha)
    return coarse.astype(np.float32)


class ClassicalInpaintStrategy:
    """默认轻量修复：多尺度 push-pull 插值，只处理掩码外接框，零第三方依赖。"""

    name = "classical"

    def inpaint(self, frame_rgb: np.ndarray, mask: np.ndarray) -> np.ndarray:
        frame = np.asarray(frame_rgb)
        m = np.asarray(mask, dtype=bool)
        if frame.ndim != 3 or frame.shape[2] != 3 or m.shape != frame.shape[:2]:
            raise ValueError("frame 需为 HxWx3，mask 需为 HxW")
        out = frame.astype(np.uint8, copy=True)
        if not m.any():
            return out
        ys, xs = np.where(m)
        ymin = max(int(ys.min()) - 2, 0)
        ymax = min(int(ys.max()) + 3, frame.shape[0])
        xmin = max(int(xs.min()) - 2, 0)
        xmax = min(int(xs.max()) + 3, frame.shape[1])
        region = frame[ymin:ymax, xmin:xmax].astype(np.float32)
        hole = m[ymin:ymax, xmin:xmax]
        filled = _push_pull_fill(region, hole)
        filled_u8 = np.clip(np.rint(filled), 0, 255).astype(np.uint8)
        out_region = out[ymin:ymax, xmin:xmax]
        out_region[hole] = filled_u8[hole]
        return out


class OpenCVInpaintStrategy:
    """可选 OpenCV TELEA 修复；仅在显式选择该后端时懒加载 cv2。"""

    name = "opencv"

    def __init__(self, radius: int = 3) -> None:
        try:
            import cv2  # type: ignore  # noqa: F401
        except ImportError as exc:
            raise QCWatermarkError(
                ERR_INVALID_ARGUMENT,
                "未安装 OpenCV，无法使用 opencv 修复后端；请安装 opencv-python 或改用 classical 后端。",
            ) from exc
        self._cv2 = cv2
        self.radius = max(1, int(radius))

    def inpaint(self, frame_rgb: np.ndarray, mask: np.ndarray) -> np.ndarray:
        frame = np.asarray(frame_rgb)
        m = np.asarray(mask, dtype=bool)
        if frame.ndim != 3 or frame.shape[2] != 3 or m.shape != frame.shape[:2]:
            raise ValueError("frame 需为 HxWx3，mask 需为 HxW")
        out = frame.astype(np.uint8, copy=True)
        if not m.any():
            return out
        bgr = np.ascontiguousarray(out[..., ::-1])
        mask_u8 = np.ascontiguousarray((m.astype(np.uint8) * 255))
        filled_bgr = self._cv2.inpaint(bgr, mask_u8, self.radius, self._cv2.INPAINT_TELEA)
        filled = filled_bgr[..., ::-1]
        out[m] = filled[m]
        return out


class ExternalAIInpaintStrategy:
    """外部修复命令适配器。

    契约：命令以 ``[*command, frame.png, mask.png, output.png]`` 调用；
    frame.png 为 RGB 图像，mask.png 为 8 位灰度（255=待修复区域）；
    命令需写出与输入同尺寸的 RGB PNG 到 output.png。命令/权重由用户自行提供。
    """

    name = "external"

    def __init__(self, command: tuple[str, ...], timeout: float = 120.0) -> None:
        if not command:
            raise ValueError("external 后端需要配置 inpaint_command")
        self.command = tuple(str(c) for c in command)
        self.timeout = float(timeout) if timeout and timeout > 0 else 120.0

    def inpaint(self, frame_rgb: np.ndarray, mask: np.ndarray) -> np.ndarray:
        frame = np.asarray(frame_rgb)
        m = np.asarray(mask, dtype=bool)
        if frame.ndim != 3 or frame.shape[2] != 3 or m.shape != frame.shape[:2]:
            raise ValueError("frame 需为 HxWx3，mask 需为 HxW")
        out = frame.astype(np.uint8, copy=True)
        if not m.any():
            return out
        with tempfile.TemporaryDirectory(prefix="qcore_subtitle_ext_") as tmp:
            root = Path(tmp)
            frame_path = root / "frame.png"
            mask_path = root / "mask.png"
            result_path = root / "result.png"
            Image.fromarray(out, "RGB").save(frame_path)
            Image.fromarray((m.astype(np.uint8) * 255), "L").save(mask_path)
            try:
                proc = subprocess.run(
                    [*self.command, str(frame_path), str(mask_path), str(result_path)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                    timeout=self.timeout,
                )
            except FileNotFoundError as exc:
                raise QCWatermarkError(
                    ERR_INVALID_ARGUMENT, f"外部修复命令不存在：{self.command[0]}") from exc
            except subprocess.TimeoutExpired as exc:
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, "外部修复命令超时") from exc
            if proc.returncode != 0:
                tail = (proc.stderr or "").strip().splitlines()[-2:]
                raise QCWatermarkError(
                    ERR_INVALID_ARGUMENT,
                    f"外部修复命令失败（{proc.returncode}）：{' / '.join(tail)}",
                )
            if not result_path.exists():
                raise QCWatermarkError(ERR_IMAGE_WRITE, "外部修复命令未生成输出图像")
            try:
                result_img = Image.open(result_path).convert("RGB")
                arr = np.asarray(result_img, dtype=np.uint8)
            except Exception as exc:  # noqa: BLE001
                raise QCWatermarkError(ERR_IMAGE_WRITE, f"外部修复输出无法读取：{exc}") from exc
            if arr.shape != frame.shape:
                raise QCWatermarkError(ERR_IMAGE_WRITE, "外部修复输出尺寸与原图不一致")
        out[m] = arr[m]
        return out


class ExternalSubtitleDetector:
    """外部字幕检测命令适配器（默认不内置 OCR）。

    契约：命令以 ``[*command, frame.png, output.json]`` 调用；output.json
    可为 ``{"regions": [...]}`` 或直接为区域列表，每项为 ``{"x","y","width","height"}``
    或 ``[x, y, width, height]``。检测结果越界部分会被裁剪到图像范围。
    """

    name = "external"

    def __init__(self, command: tuple[str, ...], timeout: float = 120.0) -> None:
        if not command:
            raise ValueError("external 检测后端需要配置 detect_command")
        self.command = tuple(str(c) for c in command)
        self.timeout = float(timeout) if timeout and timeout > 0 else 120.0

    def detect(self, frame_rgb: np.ndarray,
               regions: tuple[RegionMask, ...]) -> list[RegionMask]:
        frame = np.asarray(frame_rgb)
        if frame.ndim != 3 or frame.shape[2] != 3:
            raise ValueError("frame 需为 HxWx3 RGB 图像")
        h, w = frame.shape[:2]
        with tempfile.TemporaryDirectory(prefix="qcore_subtitle_det_") as tmp:
            root = Path(tmp)
            frame_path = root / "frame.png"
            result_path = root / "regions.json"
            Image.fromarray(frame.astype(np.uint8), "RGB").save(frame_path)
            try:
                proc = subprocess.run(
                    [*self.command, str(frame_path), str(result_path)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                    timeout=self.timeout,
                )
            except FileNotFoundError as exc:
                raise QCWatermarkError(
                    ERR_INVALID_ARGUMENT, f"外部检测命令不存在：{self.command[0]}") from exc
            except subprocess.TimeoutExpired as exc:
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, "外部检测命令超时") from exc
            if proc.returncode != 0:
                tail = (proc.stderr or "").strip().splitlines()[-2:]
                raise QCWatermarkError(
                    ERR_INVALID_ARGUMENT,
                    f"外部检测命令失败（{proc.returncode}）：{' / '.join(tail)}",
                )
            if not result_path.exists():
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, "外部检测命令未生成结果 JSON")
            try:
                data = json.loads(result_path.read_text(encoding="utf-8"))
            except Exception as exc:  # noqa: BLE001
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"外部检测结果 JSON 无法解析：{exc}") from exc
        items = data.get("regions") if isinstance(data, dict) else data
        if items is None:
            items = []
        if not isinstance(items, list):
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, "外部检测结果 regions 必须是列表")
        detections: list[RegionMask] = []
        for item in items:
            if isinstance(item, dict):
                try:
                    x, y = int(item["x"]), int(item["y"])
                    bw, bh = int(item["width"]), int(item["height"])
                except (KeyError, TypeError, ValueError) as exc:
                    raise QCWatermarkError(ERR_INVALID_ARGUMENT, "检测区域字典缺少有效 x/y/width/height") from exc
            elif isinstance(item, (list, tuple)) and len(item) == 4:
                try:
                    x, y, bw, bh = (int(v) for v in item)
                except (TypeError, ValueError) as exc:
                    raise QCWatermarkError(ERR_INVALID_ARGUMENT, "检测区域坐标必须是整数") from exc
            else:
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, "无法识别的检测区域格式")
            x0 = max(0, min(x, w))
            y0 = max(0, min(y, h))
            x1 = max(0, min(x + bw, w))
            y1 = max(0, min(y + bh, h))
            if x1 > x0 and y1 > y0:
                detections.append(RegionMask(x0, y0, x1 - x0, y1 - y0))
        return detections


def get_subtitle_detector(options: SubtitleRemovalOptions) -> Optional[SubtitleDetector]:
    name = str(options.detect_backend or "none").strip().lower()
    if name in ("none", ""):
        return None
    if name in ("external", "command", "ai", "ocr"):
        try:
            return ExternalSubtitleDetector(options.detect_command, timeout=options.timeout_seconds)
        except ValueError as exc:
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, str(exc)) from exc
    raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"未知检测后端：{options.detect_backend}")


def get_inpaint_strategy(options: SubtitleRemovalOptions) -> InpaintStrategy:
    name = str(options.inpaint_backend or "classical").strip().lower()
    if name in ("classical", "numpy", "default"):
        return ClassicalInpaintStrategy()
    if name in ("opencv", "cv2"):
        return OpenCVInpaintStrategy(radius=options.inpaint_radius)
    if name in ("external", "ai", "command"):
        try:
            return ExternalAIInpaintStrategy(options.inpaint_command, timeout=options.timeout_seconds)
        except ValueError as exc:
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, str(exc)) from exc
    raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"未知修复后端：{options.inpaint_backend}")


def _validate_options(options: SubtitleRemovalOptions) -> None:
    if not isinstance(options, SubtitleRemovalOptions):
        raise TypeError("options 必须是 SubtitleRemovalOptions")
    if not options.enabled:
        raise QCWatermarkError(
            ERR_INVALID_ARGUMENT,
            "字幕移除未启用：请设置 SubtitleRemovalOptions(enabled=True)。",
        )
    detect_name = str(options.detect_backend or "none").strip().lower()
    if detect_name not in ("none", "", "external", "command", "ai", "ocr"):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"未知检测后端：{options.detect_backend}")
    using_detector = detect_name not in ("none", "")
    if not options.regions and not using_detector:
        raise QCWatermarkError(
            ERR_INVALID_ARGUMENT,
            "请至少提供一个 RegionMask 修复区域。",
        )
    if using_detector and not options.detect_command:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "检测后端需要配置 detect_command")
    if options.sample_step != "auto":
        if (not isinstance(options.sample_step, int) or isinstance(options.sample_step, bool)
                or options.sample_step < 1):
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, "sample_step 必须是 auto 或 >=1 的整数")
    if not (0.0 <= float(options.scene_cut_threshold) <= 1.0):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "scene_cut_threshold 必须在 0..1 之间")
    if not isinstance(options.mask_dilate, int) or options.mask_dilate < 0:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "mask_dilate 必须是非负整数")
    if not (0 <= int(options.crf) <= 51):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "crf 必须在 0..51 之间")
    if options.timeout_seconds < 0:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "timeout_seconds 不能为负")


def resolve_sample_step(sample_step: int | str, fps) -> int:
    """把 auto/整数采样步长解析为整数步长；auto 按 fps 取 2/3/4（每秒至少约 8 次采样）。"""
    if sample_step != "auto":
        return max(1, int(sample_step))
    try:
        value = float(fps)
    except (TypeError, ValueError):
        value = 25.0
    if value >= 60.0:
        return 4
    if value >= 30.0:
        return 3
    return 2


def _frame_signature(frame: np.ndarray) -> np.ndarray:
    h, w = frame.shape[:2]
    step_y = max(1, h // 32)
    step_x = max(1, w // 32)
    small = frame[::step_y, ::step_x].astype(np.float32)
    return small.mean(axis=2)


def _scene_difference(prev: Optional[np.ndarray], cur: np.ndarray) -> float:
    if prev is None or prev.shape != cur.shape:
        return 1.0
    return float(np.mean(np.abs(prev - cur)) / 255.0)


def _unify_regions(previous: tuple[RegionMask, ...], current: list[RegionMask],
                   tolerance: int = 8) -> list[RegionMask]:
    """相邻检测帧区域数一致且各边变化 <= tolerance 时沿用上一帧框，抑制掩码抖动。"""
    if not previous or len(previous) != len(current):
        return list(current)
    result: list[RegionMask] = []
    for prev, cur in zip(previous, current):
        if (abs(prev.x - cur.x) <= tolerance and abs(prev.y - cur.y) <= tolerance
                and abs(prev.width - cur.width) <= tolerance
                and abs(prev.height - cur.height) <= tolerance):
            result.append(prev)
        else:
            result.append(cur)
    return result


def _mask_from_regions(width: int, height: int, regions: tuple[RegionMask, ...],
                       dilate: int) -> np.ndarray:
    if not regions:
        return np.zeros((height, width), dtype=bool)
    return build_region_mask(width, height, tuple(regions), dilate)


def build_region_mask(width: int, height: int, regions: tuple[RegionMask, ...],
                      dilate: int = 0) -> np.ndarray:
    """按区域生成 bool 掩码并可选外扩；区域越界抛 ValueError。"""
    if width <= 0 or height <= 0:
        raise ValueError("图像宽高必须大于 0")
    if dilate < 0:
        raise ValueError("dilate 不能为负")
    if not regions:
        raise ValueError("至少需要一个 RegionMask")
    mask = np.zeros((height, width), dtype=np.uint8)
    for region in regions:
        if not isinstance(region, RegionMask):
            raise TypeError("regions 元素必须是 RegionMask")
        if region.x + region.width > width or region.y + region.height > height:
            raise ValueError(
                f"修复区域 ({region.x},{region.y},{region.width},{region.height}) 超出图像范围 {width}x{height}"
            )
        mask[region.y:region.y + region.height, region.x:region.x + region.width] = 255
    if dilate > 0:
        size = 2 * int(dilate) + 1
        mask_img = Image.fromarray(mask, "L").filter(ImageFilter.MaxFilter(size))
        mask = np.asarray(mask_img, dtype=np.uint8)
    return mask > 0


def _apply_mask(frame: np.ndarray, mask: np.ndarray, strategy: InpaintStrategy) -> np.ndarray:
    original = frame.astype(np.uint8, copy=True)
    if not mask.any():
        return original
    filled = strategy.inpaint(original, mask)
    filled_arr = np.asarray(filled)
    if filled_arr.shape != original.shape:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "修复后端返回的图像尺寸不一致")
    out = original.copy()
    out[mask] = filled_arr[mask]
    return out


def remove_subtitle_image(input_path, output_path,
                          options: SubtitleRemovalOptions) -> SubtitleRemovalResult:
    """移除图片指定区域内的字幕/文字，掩码外像素保持完全不变。"""
    _validate_options(options)
    if not options.regions:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "图片字幕移除需要提供至少一个 RegionMask")
    source = Path(input_path)
    target = Path(output_path)
    if source.resolve() == target.resolve():
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "输出路径不能与输入路径相同")
    strategy = get_inpaint_strategy(options)
    try:
        with Image.open(source) as im:
            has_alpha = im.mode in ("RGBA", "LA") or ("transparency" in im.info)
            if has_alpha:
                rgba = im.convert("RGBA")
                arr = np.asarray(rgba.convert("RGB"), dtype=np.uint8)
                alpha = np.asarray(rgba.getchannel("A"), dtype=np.uint8)
            else:
                arr = np.asarray(im.convert("RGB"), dtype=np.uint8)
                alpha = None
    except Exception as exc:  # noqa: BLE001
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"无法读取图片：{exc}") from exc
    height, width = arr.shape[:2]
    mask = build_region_mask(width, height, options.regions, options.mask_dilate)
    out_rgb = _apply_mask(arr, mask, strategy)
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        if alpha is not None:
            out_rgba = np.dstack([out_rgb, alpha])
            Image.fromarray(out_rgba, "RGBA").save(target)
        else:
            Image.fromarray(out_rgb, "RGB").save(target)
    except Exception as exc:  # noqa: BLE001
        raise QCWatermarkError(ERR_IMAGE_WRITE, f"无法写入输出图片：{exc}") from exc
    return SubtitleRemovalResult(output_path=str(target), frames_processed=1,
                                 regions_used=tuple(options.regions))


def _read_exact(pipe, size: int) -> Optional[bytes]:
    chunks: list[bytes] = []
    remaining = size
    while remaining > 0:
        data = pipe.read(remaining)
        if not data:
            if not chunks:
                return None
            raise QCWatermarkError(ERR_INVALID_ARGUMENT, "视频帧数据不完整")
        chunks.append(data)
        remaining -= len(data)
    return b"".join(chunks)


def _stderr_tail(handle) -> str:
    try:
        handle.seek(0)
        lines = handle.read().decode("utf-8", errors="replace").strip().splitlines()
        return " / ".join(lines[-3:])
    except Exception:  # noqa: BLE001
        return ""


def _stop_process(proc: Optional[subprocess.Popen]) -> None:
    if proc is None:
        return
    try:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
    except Exception:  # noqa: BLE001
        pass
    for stream in (proc.stdin, proc.stdout, proc.stderr):
        try:
            if stream is not None:
                stream.close()
        except Exception:  # noqa: BLE001
            pass


def remove_subtitle_video(input_path, output_path,
                          options: SubtitleRemovalOptions,
                          progress: Optional[Callable[[int, int], None]] = None,
                          cancel_check: Optional[Callable[[], bool]] = None) -> SubtitleRemovalResult:
    """移除视频指定区域内的硬字幕，流式解码/编码并保留原尺寸、帧率与音轨。"""
    _validate_options(options)
    if not is_ffmpeg_available(options.ffmpeg, options.ffprobe):
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "未找到 ffmpeg/ffprobe，请先安装 ffmpeg。")
    ffmpeg = resolve_ffmpeg_tool(options.ffmpeg, "ffmpeg")
    ffprobe = resolve_ffmpeg_tool(options.ffprobe, "ffprobe")
    source = Path(input_path)
    target = Path(output_path)
    if not source.exists():
        raise FileNotFoundError(str(source))
    if source.resolve() == target.resolve():
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "输出路径不能与输入路径相同")
    info = probe_video(source, ffprobe)
    if info.width <= 0 or info.height <= 0:
        raise QCWatermarkError(ERR_INVALID_ARGUMENT, "无法读取视频分辨率")
    detector = get_subtitle_detector(options)
    static_mask = (build_region_mask(info.width, info.height, options.regions, options.mask_dilate)
                   if detector is None else None)
    strategy = get_inpaint_strategy(options)
    fps = info.fps if info.fps and info.fps > 0 else "25/1"
    sample_step = resolve_sample_step(options.sample_step, fps) if detector is not None else 1
    detection_calls = 0
    last_signature: Optional[np.ndarray] = None
    prev_regions: tuple[RegionMask, ...] = ()
    final_regions: tuple[RegionMask, ...] = tuple(options.regions)
    dynamic_mask = np.zeros((info.height, info.width), dtype=bool)
    frame_bytes = info.width * info.height * 3
    target.parent.mkdir(parents=True, exist_ok=True)
    suffix = target.suffix or ".mp4"
    deadline = (time.monotonic() + float(options.timeout_seconds)) if options.timeout_seconds > 0 else None

    with tempfile.TemporaryDirectory(prefix="qcore_subtitle_") as tmp:
        tmp_dir = Path(tmp)
        temp_video = tmp_dir / f"video{suffix}"
        temp_output = target.parent / f".{target.name}.tmp{suffix}"
        dec_err = tempfile.TemporaryFile()
        enc_err = tempfile.TemporaryFile()
        mux_err = tempfile.TemporaryFile()
        decoder = None
        encoder = None
        try:
            decoder = subprocess.Popen(
                [ffmpeg, "-v", "error", "-i", str(source), "-map", "0:v:0",
                 "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                stdout=subprocess.PIPE, stderr=dec_err,
            )
            encoder = subprocess.Popen(
                [ffmpeg, "-y", "-v", "error", "-f", "rawvideo",
                 "-pix_fmt", "rgb24", "-s", f"{info.width}x{info.height}",
                 "-framerate", str(fps), "-i", "-", "-an",
                 "-c:v", "libx264", "-preset", str(options.preset),
                 "-crf", str(int(options.crf)), "-pix_fmt", "yuv420p",
                 str(temp_video)],
                stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=enc_err,
            )
            total = int(info.n_frames) if info.n_frames and info.n_frames > 0 else 0
            frame_count = 0
            while True:
                if cancel_check is not None and cancel_check():
                    raise QCWatermarkError(ERR_CANCELLED, "字幕移除已取消")
                if deadline is not None and time.monotonic() > deadline:
                    raise QCWatermarkError(ERR_INVALID_ARGUMENT, "字幕移除处理超时")
                raw = _read_exact(decoder.stdout, frame_bytes)
                if raw is None:
                    break
                frame = np.frombuffer(raw, dtype=np.uint8).reshape(info.height, info.width, 3)
                if detector is None:
                    frame_mask = static_mask
                else:
                    frame_index = frame_count
                    signature = _frame_signature(frame)
                    scene_cut = (last_signature is not None
                                 and _scene_difference(last_signature, signature)
                                 > float(options.scene_cut_threshold))
                    if frame_index == 0 or frame_index % sample_step == 0 or scene_cut:
                        raw_regions = detector.detect(frame, tuple(options.regions))
                        detection_calls += 1
                        if frame_index == 0 or scene_cut:
                            current_regions = tuple(raw_regions)
                        else:
                            current_regions = tuple(_unify_regions(prev_regions, raw_regions))
                        prev_regions = current_regions
                        final_regions = current_regions
                        dynamic_mask = _mask_from_regions(
                            info.width, info.height, current_regions, options.mask_dilate)
                    last_signature = signature
                    frame_mask = dynamic_mask
                processed = _apply_mask(frame, frame_mask, strategy)
                try:
                    encoder.stdin.write(processed.tobytes())
                except BrokenPipeError as exc:
                    raise QCWatermarkError(ERR_INVALID_ARGUMENT, "ffmpeg 编码进程异常退出") from exc
                frame_count += 1
                if progress is not None:
                    progress(frame_count, total)
            try:
                encoder.stdin.close()
            except Exception:  # noqa: BLE001
                pass
            dec_rc = decoder.wait()
            enc_rc = encoder.wait()
            if dec_rc != 0:
                tail = _stderr_tail(dec_err)
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"ffmpeg 解码失败：{tail}")
            if enc_rc != 0 or not temp_video.exists():
                tail = _stderr_tail(enc_err)
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"ffmpeg 编码失败：{tail}")
            if frame_count <= 0:
                raise QCWatermarkError(ERR_INVALID_ARGUMENT, "视频字幕移除失败：未能解码出任何帧")
            if total <= 0 and progress is not None:
                progress(frame_count, frame_count)
            _stop_process(decoder)
            _stop_process(encoder)
            decoder = None
            encoder = None
            if options.preserve_audio and info.has_audio:
                base_mux = [
                    ffmpeg, "-y", "-v", "error", "-i", str(temp_video),
                    "-i", str(source), "-map", "0:v:0", "-map", "1:a:0",
                    "-c:v", "copy", "-shortest",
                ]
                ok = False
                last_err = ""
                for audio_args in (["-c:a", "copy"], ["-c:a", "aac", "-b:a", "192k"]):
                    try:
                        mux_err.seek(0)
                        mux_err.truncate(0)
                    except Exception:  # noqa: BLE001
                        pass
                    proc = subprocess.run(
                        [*base_mux, *audio_args, str(temp_output)],
                        stdout=subprocess.DEVNULL, stderr=mux_err,
                    )
                    if proc.returncode == 0 and temp_output.exists():
                        ok = True
                        break
                    last_err = _stderr_tail(mux_err)
                if not ok:
                    raise QCWatermarkError(ERR_INVALID_ARGUMENT, f"ffmpeg 音轨合并失败：{last_err}")
                os.replace(temp_output, target)
            else:
                shutil.move(str(temp_video), str(target))
        except Exception:
            _stop_process(decoder)
            _stop_process(encoder)
            try:
                if temp_output.exists():
                    temp_output.unlink()
            except OSError:
                pass
            raise
        finally:
            _stop_process(decoder)
            _stop_process(encoder)
            for handle in (dec_err, enc_err, mux_err):
                try:
                    handle.close()
                except Exception:  # noqa: BLE001
                    pass
    return SubtitleRemovalResult(output_path=str(target), frames_processed=frame_count,
                                 regions_used=tuple(final_regions),
                                 detection_calls=detection_calls)
