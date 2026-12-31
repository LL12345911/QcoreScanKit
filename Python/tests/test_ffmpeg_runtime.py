# -*- coding: utf-8 -*-
"""ffmpeg/ffprobe 打包路径解析测试。"""

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from qcore_watermark._ffmpeg import resolve_ffmpeg_tool, tool_available
from qcore_watermark.video import is_ffmpeg_available


class FfmpegResolverTests(unittest.TestCase):
    def test_env_dir_has_priority_for_default_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ff = root / "ffmpeg"
            fp = root / "ffprobe"
            ff.write_bytes(b"ffmpeg")
            fp.write_bytes(b"ffprobe")
            env = {k: v for k, v in os.environ.items()
                   if k not in ("QCORE_FFMPEG", "QCORE_FFPROBE", "QCORE_FFMPEG_DIR")}
            env["QCORE_FFMPEG_DIR"] = str(root)
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(Path(resolve_ffmpeg_tool("ffmpeg", "ffmpeg")).resolve(), ff.resolve())
                self.assertEqual(Path(resolve_ffmpeg_tool("ffprobe", "ffprobe")).resolve(), fp.resolve())
                self.assertTrue(is_ffmpeg_available())

    def test_direct_env_and_explicit_override(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            custom = root / "my-ffmpeg"
            custom.write_bytes(b"x")
            env = {k: v for k, v in os.environ.items()
                   if k not in ("QCORE_FFMPEG", "QCORE_FFPROBE", "QCORE_FFMPEG_DIR")}
            env["QCORE_FFMPEG"] = str(custom)
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(resolve_ffmpeg_tool("ffmpeg", "ffmpeg"), str(custom))
                self.assertEqual(resolve_ffmpeg_tool("/custom/path/ffmpeg", "ffmpeg"),
                                 "/custom/path/ffmpeg")
            self.assertTrue(tool_available(str(custom)))
            self.assertFalse(tool_available(str(root / "missing")))


if __name__ == "__main__":
    unittest.main()
