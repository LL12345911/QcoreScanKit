# -*- coding: utf-8 -*-
"""P12：下采样鲁棒性（0.5/0.75 反向上采样替代滤波）与多水印叠加层。"""
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from qcore_watermark import attack, blind, cli, watermark
from qcore_watermark.errors import QCWatermarkError, WatermarkOptions

PAYLOAD = "Qcore-P12-缩放恢复"


class DownscaleRecoveryTests(unittest.TestCase):
    def setUp(self):
        watermark.clear_extract_cache()

    def _carrier(self):
        return watermark.create_carrier_image(PAYLOAD, 600, 600,
                                              WatermarkOptions(algorithm=1, frame_ecc=True))

    def test_scale_075_recovered(self):
        carrier = self._carrier()
        small = attack.resize(carrier, 450, 450)
        result = watermark.extract(small)
        self.assertIsNotNone(result, "0.75 下采样后应可通过双三次/Lanczos 反向上采样恢复")
        self.assertEqual(result.text, PAYLOAD)

    def test_scale_05_recovered(self):
        carrier = self._carrier()
        small = attack.resize(carrier, 300, 300)
        result = watermark.extract(small)
        self.assertIsNotNone(result, "0.5 下采样后应可通过 Lanczos 反向上采样恢复")
        self.assertEqual(result.text, PAYLOAD)


class LayerStackTests(unittest.TestCase):
    DCT_PAYLOAD = "Qcore-P12-DCT层"
    BLIND_PAYLOAD = "Qcore-P12-盲水印层"

    def _base(self):
        return blind.create_blank_carrier_image(600, 600)

    def test_embed_and_extract_both_layers(self):
        out = watermark.embed_layers(self._base(), [
            watermark.WatermarkLayer(self.DCT_PAYLOAD, 0),
            watermark.WatermarkLayer(self.BLIND_PAYLOAD, 1),
        ])
        results = watermark.extract_layers(out)
        by_alg = {int(r.algorithm): r.text for r in results}
        self.assertEqual(by_alg.get(0), self.DCT_PAYLOAD)
        self.assertEqual(by_alg.get(1), self.BLIND_PAYLOAD)

    def test_layer_order_independent(self):
        out = watermark.embed_layers(self._base(), [
            watermark.WatermarkLayer(self.BLIND_PAYLOAD, 1),
            watermark.WatermarkLayer(self.DCT_PAYLOAD, 0),
        ])
        texts = {r.text for r in watermark.extract_layers(out)}
        self.assertEqual(texts, {self.DCT_PAYLOAD, self.BLIND_PAYLOAD})

    def test_duplicate_algorithm_rejected(self):
        with self.assertRaises(QCWatermarkError):
            watermark.embed_layers(self._base(), [
                watermark.WatermarkLayer("A", 0),
                watermark.WatermarkLayer("B", 0),
            ])

    def test_cli_layers_roundtrip_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / "layers.png"
            with redirect_stdout(io.StringIO()):
                code = cli.main(["layers-generate", "--dct-payload", self.DCT_PAYLOAD,
                                 "--blind-payload", self.BLIND_PAYLOAD,
                                 "--size", "600x600", "-o", str(out_path)])
            self.assertEqual(code, 0)
            self.assertTrue(out_path.is_file())
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = cli.main(["layers-extract", str(out_path), "--json"])
            self.assertEqual(code, 0)
            data = json.loads(buf.getvalue())
            self.assertTrue(data["success"])
            texts = {layer["text"] for layer in data["layers"]}
            self.assertEqual(texts, {self.DCT_PAYLOAD, self.BLIND_PAYLOAD})


if __name__ == "__main__":
    unittest.main()