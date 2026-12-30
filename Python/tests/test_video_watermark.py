# -*- coding: utf-8 -*-
"""视频水印（video.embed_video / extract_video / CLI）回归；本机无 ffmpeg 时自动跳过。"""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from qcore_watermark import cli, video
from qcore_watermark.errors import BlindWatermarkOptions

PAYLOAD = "Qcore-VIDEO-水印-2026"
HAS_FFMPEG = video.is_ffmpeg_available()


def _make_video(path: Path, seconds: float = 1.2, rate: int = 5) -> bool:
    cmd = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
           "-i", f"testsrc2=size=600x600:rate={rate}:duration={seconds}",
           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20", str(path)]
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


@unittest.skipUnless(HAS_FFMPEG, "本机未安装 ffmpeg/ffprobe")
class VideoWatermarkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.tmp = Path(cls._tmp.name)
        cls.src = cls.tmp / "in.mp4"
        if not _make_video(cls.src):
            raise unittest.SkipTest("ffmpeg 无法生成测试视频")

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_probe_video(self):
        info = video.probe_video(self.src)
        self.assertEqual((info.width, info.height), (600, 600))
        self.assertEqual(info.n_frames, 6)
        self.assertFalse(info.has_audio)

    def test_embed_and_extract_video(self):
        out = self.tmp / "out.mp4"
        opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=True)
        out_info = video.embed_video(self.src, out, PAYLOAD, opts)
        self.assertEqual((out_info.width, out_info.height, out_info.n_frames), (600, 600, 6))
        result = video.extract_video(out, opts)
        self.assertIsNotNone(result)
        self.assertEqual(result.text, PAYLOAD)
        self.assertEqual(result.votes, 6)
        self.assertEqual(result.frame_bits, 512)
        # max_frames 采样路径
        sampled = video.extract_video(out, opts, max_frames=2)
        self.assertIsNotNone(sampled)
        self.assertEqual(sampled.text, PAYLOAD)
        self.assertEqual(sampled.total_frames, 2)
        # 未嵌水印的视频提取失败
        self.assertIsNone(video.extract_video(self.src, opts, max_frames=2))

    def test_cli_roundtrip(self):
        out = self.tmp / "cli_out.mp4"
        self.assertEqual(cli.main(["video-generate", str(self.src), PAYLOAD, "-o", str(out), "--ecc"]), 0)
        self.assertTrue(out.exists())
        self.assertEqual(cli.main(["video-extract", str(out), "--ecc"]), 0)
        self.assertEqual(cli.main(["video-extract", str(self.src), "--max-frames", "1"]), 1)


if __name__ == "__main__":
    unittest.main()