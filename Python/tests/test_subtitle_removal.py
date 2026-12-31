# -*- coding: utf-8 -*-
"""硬字幕 / 局部遮挡移除（P1 ROI 管线 + P2 修复后端策略）回归测试。"""

import hashlib
import io
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

import numpy as np
from PIL import Image

from qcore_watermark import cli, video
from qcore_watermark.errors import ERR_CANCELLED, ERR_INVALID_ARGUMENT, QCWatermarkError
from qcore_watermark.subtitle_removal import (
    ClassicalInpaintStrategy,
    ExternalAIInpaintStrategy,
    RegionMask,
    SubtitleRemovalOptions,
    build_region_mask,
    get_inpaint_strategy,
    remove_subtitle_image,
    remove_subtitle_video,
)

HAS_FFMPEG = video.is_ffmpeg_available()


def _make_gradient_with_text(width=220, height=160, region=RegionMask(40, 60, 140, 36)):
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float32)
    clean = np.stack([
        80 + xx / width * 80,
        90 + yy / height * 70,
        110 + (xx + yy) / (width + height) * 60,
    ], axis=-1)
    clean = np.clip(clean, 0, 255).astype(np.uint8)
    frame = clean.copy()
    y0, x0 = region.y + 8, region.x + 10
    frame[y0:y0 + 8, x0:region.x + region.width - 10] = 30
    frame[y0 + 16:y0 + 22, x0 + 10:region.x + region.width - 20] = 40
    return frame, clean


def _make_video(path: Path, seconds: float = 1.0, rate: int = 8) -> bool:
    cmd = [
        "ffmpeg", "-y", "-v", "error",
        "-f", "lavfi", "-i", f"testsrc2=size=320x240:rate={rate}:duration={seconds}",
        "-f", "lavfi", "-i", f"sine=frequency=440:duration={seconds}",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20",
        "-c:a", "aac", "-b:a", "64k", "-shortest", str(path),
    ]
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


class RegionMaskTests(unittest.TestCase):
    def test_validation_and_mask_dilation(self):
        with self.assertRaises(ValueError):
            RegionMask(-1, 0, 10, 10)
        with self.assertRaises(ValueError):
            RegionMask(0, 0, 0, 10)
        mask = build_region_mask(100, 80, (RegionMask(20, 10, 30, 20),), dilate=0)
        self.assertEqual(int(mask.sum()), 600)
        self.assertTrue(mask[10, 20])
        self.assertFalse(mask[9, 20])
        dilated = build_region_mask(100, 80, (RegionMask(20, 10, 30, 20),), dilate=4)
        self.assertGreater(int(dilated.sum()), 600)
        self.assertTrue(dilated[6, 20])
        with self.assertRaises(ValueError):
            build_region_mask(100, 80, (RegionMask(80, 0, 30, 10),))
        with self.assertRaises(ValueError):
            build_region_mask(100, 80, (), 0)
        with self.assertRaises(TypeError):
            build_region_mask(100, 80, (("0", 0, 5, 5),), 0)


class InpaintStrategyTests(unittest.TestCase):
    def test_classical_only_changes_mask_and_reconstructs_background(self):
        frame, clean = _make_gradient_with_text()
        region = RegionMask(40, 60, 140, 36)
        mask = build_region_mask(220, 160, (region,), 0)
        strategy = ClassicalInpaintStrategy()
        out = strategy.inpaint(frame, mask)
        self.assertEqual(out.shape, frame.shape)
        self.assertEqual(out.dtype, np.uint8)
        self.assertTrue(np.array_equal(out[~mask], frame[~mask]))
        self.assertFalse(np.array_equal(out[mask], frame[mask]))
        diff = np.abs(out[mask].astype(np.float32) - clean[mask].astype(np.float32))
        mae = float(diff.mean())
        self.assertLess(mae, 10.0)
        # 空掩码直接原样返回
        empty = np.zeros(frame.shape[:2], dtype=bool)
        self.assertTrue(np.array_equal(strategy.inpaint(frame, empty), frame))

    def test_opencv_backend_missing_gives_clear_error(self):
        try:
            import cv2  # type: ignore  # noqa: F401
        except ImportError:
            with self.assertRaises(QCWatermarkError) as ctx:
                get_inpaint_strategy(SubtitleRemovalOptions(
                    enabled=True, regions=(RegionMask(0, 0, 4, 4),), inpaint_backend="opencv"))
            self.assertEqual(ctx.exception.code, ERR_INVALID_ARGUMENT)
            self.assertIn("OpenCV", str(ctx.exception))
            return
        frame, _clean = _make_gradient_with_text()
        mask = build_region_mask(220, 160, (RegionMask(40, 60, 140, 36),), 0)
        out = get_inpaint_strategy(SubtitleRemovalOptions(
            enabled=True, regions=(RegionMask(40, 60, 140, 36),), inpaint_backend="opencv",
        )).inpaint(frame, mask)
        self.assertEqual(out.shape, frame.shape)
        self.assertTrue(np.array_equal(out[~mask], frame[~mask]))

    def test_external_backend_adapter_contract(self):
        frame, _clean = _make_gradient_with_text()
        mask = build_region_mask(220, 160, (RegionMask(40, 60, 140, 36),), 0)
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "adapter.py"
            script.write_text(
                "import sys\n"
                "from PIL import Image\n"
                "frame, mask, out = sys.argv[1:4]\n"
                "img = Image.open(frame).convert('RGB')\n"
                "m = Image.open(mask).convert('L')\n"
                "px = img.load(); mp = m.load()\n"
                "for y in range(img.height):\n"
                "    for x in range(img.width):\n"
                "        if mp[x, y] > 127:\n"
                "            px[x, y] = (10, 20, 30)\n"
                "img.save(out, format='PNG')\n",
                encoding="utf-8",
            )
            strategy = ExternalAIInpaintStrategy((sys.executable, str(script)))
            out = strategy.inpaint(frame, mask)
        self.assertTrue(np.array_equal(out[~mask], frame[~mask]))
        self.assertTrue(np.all(out[mask] == np.array([10, 20, 30], dtype=np.uint8)))

    def test_external_backend_failures(self):
        frame, _clean = _make_gradient_with_text()
        mask = build_region_mask(220, 160, (RegionMask(40, 60, 140, 36),), 0)
        with self.assertRaises(QCWatermarkError):
            ExternalAIInpaintStrategy((sys.executable, "-c", "import sys; sys.exit(3)")).inpaint(frame, mask)
        with self.assertRaises(QCWatermarkError):
            ExternalAIInpaintStrategy(("/nonexistent/command",)).inpaint(frame, mask)
        with self.assertRaises(ValueError):
            ExternalAIInpaintStrategy(())
        with self.assertRaises(QCWatermarkError):
            get_inpaint_strategy(SubtitleRemovalOptions(
                enabled=True, regions=(RegionMask(0, 0, 4, 4),), inpaint_backend="external"))


class SubtitleRemovalImageTests(unittest.TestCase):
    def test_image_roi_removal_and_alpha_preserved(self):
        frame, clean = _make_gradient_with_text()
        region = RegionMask(40, 60, 140, 36)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "in.png"
            dst = root / "out.png"
            Image.fromarray(frame, "RGB").save(src)
            result = remove_subtitle_image(src, dst, SubtitleRemovalOptions(
                enabled=True, regions=(region,), mask_dilate=0))
            self.assertEqual(result.output_path, str(dst))
            self.assertEqual(result.frames_processed, 1)
            out = np.asarray(Image.open(dst).convert("RGB"), dtype=np.uint8)
            mask = build_region_mask(220, 160, (region,), 0)
            self.assertTrue(np.array_equal(out[~mask], frame[~mask]))
            mae = float(np.abs(out[mask].astype(np.float32) - clean[mask].astype(np.float32)).mean())
            self.assertLess(mae, 10.0)

            # RGBA 保留 alpha 通道
            rgba = np.dstack([frame, np.full(frame.shape[:2], 123, dtype=np.uint8)])
            rgba_src = root / "in_rgba.png"
            rgba_dst = root / "out_rgba.png"
            Image.fromarray(rgba, "RGBA").save(rgba_src)
            remove_subtitle_image(rgba_src, rgba_dst, SubtitleRemovalOptions(
                enabled=True, regions=(region,), mask_dilate=0))
            out_rgba = np.asarray(Image.open(rgba_dst).convert("RGBA"))
            self.assertTrue(np.all(out_rgba[..., 3] == 123))

            # 同路径输出、未启用、缺区域、越界区域均报错
            with self.assertRaises(QCWatermarkError):
                remove_subtitle_image(src, src, SubtitleRemovalOptions(
                    enabled=True, regions=(region,)))
            with self.assertRaises(QCWatermarkError):
                remove_subtitle_image(src, root / "x.png", SubtitleRemovalOptions(
                    regions=(region,)))
            with self.assertRaises(QCWatermarkError):
                remove_subtitle_image(src, root / "x.png", SubtitleRemovalOptions(
                    enabled=True))
            with self.assertRaises(ValueError):
                remove_subtitle_image(src, root / "x.png", SubtitleRemovalOptions(
                    enabled=True, regions=(RegionMask(200, 150, 40, 20),)))

    def test_cli_image_and_invalid_args(self):
        frame, _clean = _make_gradient_with_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "in.png"
            dst = root / "out.png"
            Image.fromarray(frame, "RGB").save(src)
            out = io.StringIO()
            err = io.StringIO()
            with redirect_stdout(out), redirect_stderr(err):
                code = cli.main(["subtitle-remove-image", str(src), "-o", str(dst),
                                 "-r", "40,60,140,36", "--dilate", "0"])
            self.assertEqual(code, 0, err.getvalue())
            self.assertIn("已生成", out.getvalue())
            self.assertTrue(dst.exists())
            with redirect_stderr(io.StringIO()):
                self.assertEqual(cli.main(["subtitle-remove-image", str(src), "-o", str(root / "a.png"),
                                           "-r", "bad"]), 2)
                self.assertEqual(cli.main(["subtitle-remove-image", str(src), "-o", str(root / "b.png")]), 2)
                self.assertEqual(cli.main(["subtitle-remove-image", str(src), "-o", str(root / "c.png"),
                                           "-r", "40,60,4,4", "--backend", "opencv"]),
                                 2 if not _is_cv2_available() else 0)


def _is_cv2_available() -> bool:
    try:
        import cv2  # type: ignore  # noqa: F401
        return True
    except ImportError:
        return False


@unittest.skipUnless(HAS_FFMPEG, "本机未安装 ffmpeg/ffprobe")
class SubtitleRemovalVideoTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls._tmp.name)
        cls.src = cls.root / "in.mp4"
        if not _make_video(cls.src):
            raise unittest.SkipTest("ffmpeg 无法生成测试视频")

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def _options(self, **kwargs):
        base = dict(
            enabled=True,
            regions=(RegionMask(20, 20, 100, 40),),
            mask_dilate=2,
            crf=18,
            preset="ultrafast",
        )
        base.update(kwargs)
        return SubtitleRemovalOptions(**base)

    def test_video_roi_streaming_audio_and_progress(self):
        src_hash = hashlib.sha256(self.src.read_bytes()).hexdigest()
        out = self.root / "out.mp4"
        info = video.probe_video(self.src)
        progress = []
        result = remove_subtitle_video(
            self.src, out, self._options(),
            progress=lambda done, total: progress.append((done, total)),
        )
        self.assertEqual(result.output_path, str(out))
        self.assertGreater(result.frames_processed, 0)
        self.assertTrue(out.exists())
        out_info = video.probe_video(out)
        self.assertEqual((out_info.width, out_info.height), (info.width, info.height))
        self.assertEqual(out_info.fps, info.fps)
        self.assertAlmostEqual(out_info.n_frames, info.n_frames, delta=1)
        self.assertTrue(out_info.has_audio)
        self.assertEqual(progress[-1][0], result.frames_processed)
        self.assertGreaterEqual(progress[-1][1], result.frames_processed)
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), src_hash)

    def test_video_no_audio_and_cancel(self):
        out = self.root / "out_noaudio.mp4"
        result = remove_subtitle_video(self.src, out, self._options(preserve_audio=False))
        self.assertTrue(out.exists())
        self.assertFalse(video.probe_video(out).has_audio)
        self.assertGreater(result.frames_processed, 0)

        cancelled = self.root / "cancelled.mp4"
        with self.assertRaises(QCWatermarkError) as ctx:
            remove_subtitle_video(self.src, cancelled, self._options(),
                                  cancel_check=lambda: True)
        self.assertEqual(ctx.exception.code, ERR_CANCELLED)
        self.assertFalse(cancelled.exists())

        with self.assertRaises(QCWatermarkError):
            remove_subtitle_video(self.src, self.src, self._options())

    def test_video_external_detector_sampling_and_scene_cut(self):
        from qcore_watermark.subtitle_removal import ExternalSubtitleDetector
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            count_file = root / "calls.txt"
            script = root / "detector.py"
            script.write_text(
                "import json, sys\n"
                "from pathlib import Path\n"
                "frame, out = sys.argv[1:3]\n"
                f"Path({str(count_file)!r}).open('a').write('x')\n"
                "Path(out).write_text(json.dumps({'regions': [\n"
                "    {'x': 20, 'y': 20, 'width': 100, 'height': 40}\n"
                "]}), encoding='utf-8')\n",
                encoding="utf-8",
            )
            command = (sys.executable, str(script))
            out = root / "det_out.mp4"
            opts = self._options(
                regions=(),
                detect_backend="external",
                detect_command=command,
                sample_step=2,
                scene_cut_threshold=1.0,
            )
            result = remove_subtitle_video(self.src, out, opts)
            self.assertTrue(out.exists())
            frames = result.frames_processed
            expected_calls = len(range(0, frames, 2))
            self.assertEqual(result.detection_calls, expected_calls)
            self.assertEqual(len(count_file.read_text(encoding="utf-8")), expected_calls)
            self.assertEqual(result.regions_used, (RegionMask(20, 20, 100, 40),))
            self.assertTrue(video.probe_video(out).has_audio)

            # 场景阈值 0.0 会让每帧都触发检测（场景切换强制重检）
            out2 = root / "det_all.mp4"
            count_file.unlink()
            opts2 = self._options(
                regions=(),
                detect_backend="external",
                detect_command=command,
                sample_step=4,
                scene_cut_threshold=-0.0 if False else 0.0,
            )
            result2 = remove_subtitle_video(self.src, out2, opts2)
            self.assertGreater(result2.detection_calls, expected_calls)
            self.assertEqual(result2.detection_calls, result2.frames_processed)

            # 检测命令失败 / 缺少命令 / 未知后端
            with self.assertRaises(QCWatermarkError):
                ExternalSubtitleDetector((sys.executable, "-c", "import sys; sys.exit(2)")).detect(
                    np.zeros((20, 20, 3), dtype=np.uint8), ())
            with self.assertRaises(QCWatermarkError):
                remove_subtitle_video(self.src, root / "x.mp4", self._options(
                    regions=(), detect_backend="external"))
            with self.assertRaises(QCWatermarkError):
                remove_subtitle_video(self.src, root / "y.mp4", self._options(
                    regions=(RegionMask(1, 1, 4, 4),), detect_backend="unknown"))

    def test_cli_video(self):
        out = self.root / "cli_out.mp4"
        buf = io.StringIO()
        with redirect_stdout(buf), redirect_stderr(io.StringIO()):
            code = cli.main([
                "subtitle-remove-video", str(self.src), "-o", str(out),
                "-r", "20,20,100,40", "--dilate", "2", "--preset", "ultrafast",
            ])
        self.assertEqual(code, 0)
        self.assertTrue(out.exists())
        self.assertTrue(video.probe_video(out).has_audio)


if __name__ == "__main__":
    unittest.main()
