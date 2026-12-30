"""取消任务响应测试：水印嵌入/提取与接口下载支持快速协作取消。"""

from __future__ import annotations

import io
import threading
import unittest
from unittest import mock

from PIL import Image

from qcore_watermark import api_batch, watermark
from qcore_watermark.errors import ERR_CANCELLED, QCWatermarkError, WatermarkOptions


class CancelResponsivenessTests(unittest.TestCase):
    def test_embed_blind_checks_cancel_during_band_loop(self):
        image = Image.new("RGBA", (800, 800), (120, 130, 140, 255))
        calls = {"n": 0}

        def cancel():
            calls["n"] += 1
            return calls["n"] >= 4

        with self.assertRaises(QCWatermarkError) as ctx:
            watermark.embed_image(image, "cancel-test", WatermarkOptions(algorithm=1),
                                  cancel=cancel)
        self.assertEqual(ctx.exception.code, ERR_CANCELLED)
        self.assertGreaterEqual(calls["n"], 4)

    def test_embed_dct_and_carrier_honor_pre_cancel(self):
        image = Image.new("RGBA", (600, 600), (120, 130, 140, 255))
        for fn in (
            lambda: watermark.embed_image(image, "x", WatermarkOptions(algorithm=0),
                                          cancel=lambda: True),
            lambda: watermark.create_carrier_image("x", 600, 600, WatermarkOptions(algorithm=0),
                                                   cancel=lambda: True),
        ):
            with self.assertRaises(QCWatermarkError) as ctx:
                fn()
            self.assertEqual(ctx.exception.code, ERR_CANCELLED)

    def test_api_chunked_read_cancels_mid_stream(self):
        event = threading.Event()

        class FakeResponse:
            def __init__(self):
                self.calls = 0

            def read(self, _size):
                self.calls += 1
                if self.calls == 1:
                    event.set()
                    return b"a" * 16
                return b"b" * 16

        with self.assertRaises(api_batch.ApiBatchCancelled):
            api_batch._read_response_bytes(FakeResponse(), 1024, event, "测试")

    def test_api_process_one_passes_cancel_to_extract(self):
        buf = io.BytesIO()
        Image.new("RGB", (128, 128), (80, 90, 100)).save(buf, format="PNG")
        data = buf.getvalue()
        cfg = api_batch.ApiBatchConfig(url_template="https://example.com", timeout=5)
        event = threading.Event()
        seen = {}

        def fake_extract(img, **kwargs):
            seen.update(kwargs)
            event.set()
            return None

        with mock.patch.object(api_batch, "download_image", return_value=data), \
                mock.patch.object(api_batch.watermark, "extract", side_effect=fake_extract):
            record = api_batch._process_one(1, "https://example.com/a.png", cfg, {}, event)
        self.assertTrue(callable(seen.get("cancel")))
        self.assertTrue(seen["cancel"]())
        self.assertEqual(record["status"], "已取消")


if __name__ == "__main__":
    unittest.main()
