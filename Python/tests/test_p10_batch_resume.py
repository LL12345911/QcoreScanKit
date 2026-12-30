# -*- coding: utf-8 -*-
"""批量处理页：并发 worker 与断点续跑测试（PySide6 离屏）。"""

from __future__ import annotations

import unittest
from pathlib import Path

from PIL import Image

from qcore_watermark import watermark
from tests._qt_helpers import close_app, make_app, pump, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class BatchResumeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_p10_batch_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def pump(self, timeout: float = 30.0, condition=None):
        return pump(self.qt_app, self.app, timeout, condition)

    def _reset_batch(self):
        app = self.app
        app._select_tab("batch")
        bat = app.tab_instances["batch"]
        bat._clear_files()
        bat.overwrite.setChecked(True)
        bat.resume_chk.setChecked(True)
        return bat

    def test_01_config_persists_resume_and_workers(self):
        bat = self._reset_batch()
        bat.resume_chk.setChecked(False)
        bat.workers_spin.setValue(4)
        bat._save_config()
        section = bat.config.section("batch")
        self.assertFalse(bool(section.get("resume")))
        self.assertEqual(int(section.get("workers")), 4)
        bat.config.data["batch"].pop("resume", None)
        bat.config.data["batch"].pop("workers", None)
        bat._apply_config()
        self.assertTrue(bat.resume_chk.isChecked())
        self.assertEqual(bat.workers_spin.value(), 2)
        bat.resume_chk.setChecked(True)
        bat.workers_spin.setValue(2)

    def test_02_resume_state_roundtrip_and_clear(self):
        bat = self._reset_batch()
        bat._clear_resume_state()
        state = {"a": {"status": "成功", "summary": "ok"}}
        bat._write_resume_state("sigA", state)
        self.assertEqual(bat._load_resume_state("sigA"), state)
        self.assertEqual(bat._load_resume_state("sigB"), {})
        bat._clear_resume_state()
        self.assertFalse(bat._resume_state_path().is_file())

    def test_03_concurrent_generate_with_resume_skip(self):
        app = self.app
        bat = self._reset_batch()
        src_dir = self.tmp_path / "p10_src"
        src_dir.mkdir(exist_ok=True)
        srcs = []
        for i in range(1, 4):
            p = src_dir / f"pic{i}.png"
            Image.new("RGB", (32, 32), (100 + i, 120, 140)).save(p)
            srcs.append(str(p))
        out_dir = self.tmp_path / "p10_out"
        out_dir.mkdir(exist_ok=True)
        bat._files = list(srcs)
        bat._rel_paths = {p: Path(p).name for p in srcs}
        bat._rebuild_file_tree()
        bat.operation.setCurrentIndex(1)  # 批量生成水印
        bat._sync_operation()
        bat.generate_mode.setCurrentIndex(1)  # 按载体尺寸新建
        bat.gen_w.setValue(600)
        bat.gen_h.setValue(600)
        bat.output_dir.set(str(out_dir), notify=False)
        bat.workers_spin.setValue(2)
        bat.resume_chk.setChecked(True)

        gen_cfg = bat._validate_generate()
        sig = bat._resume_signature(True, bat.algorithm.currentIndex(), gen_cfg)
        seeded_output = out_dir / "pic1_watermarked.png"
        Image.new("RGB", (600, 600), (200, 200, 200)).save(seeded_output)
        seeded = {
            "file": srcs[0], "name": "pic1.png", "relative": "pic1.png", "index": 1,
            "status": "成功", "summary": "seed", "output": str(seeded_output), "error": "",
            "text": "", "payload": "", "algorithm": 0, "algorithm_name": "标准 DCT",
            "extended": False, "confidence": 0.0, "frame_bits": 0, "block_count": 0,
            "width": 600, "height": 600, "elapsed_ms": 1,
        }
        bat._write_resume_state(sig, {str(Path(srcs[0]).resolve()): seeded})

        bat._start()
        self.assertTrue(self.pump(timeout=90, condition=lambda: not app.busy and len(bat._results) >= 3),
                        f"批量生成未完成：{len(bat._results)} 项")
        self.assertEqual(len(bat._results), 3)
        resumed = [r for r in bat._results if str(r.get("summary", "")).startswith("断点续跑")]
        self.assertEqual(len(resumed), 1, "上次成功的文件应被断点续跑跳过")
        for i in (2, 3):
            out_path = out_dir / f"pic{i}_watermarked.png"
            self.assertTrue(out_path.is_file(), f"缺少输出：{out_path}")
        self.assertFalse(bat._resume_state_path().is_file(), "全部完成后应清理断点记录")

    def test_04_concurrent_extract(self):
        app = self.app
        bat = self._reset_batch()
        src_dir = self.tmp_path / "p10_extract"
        src_dir.mkdir(exist_ok=True)
        paths = []
        payloads = {}
        for i in range(1, 4):
            payload = f"Qcore-P10-{i}"
            img = watermark.create_carrier_image(payload, 600, 600)
            p = src_dir / f"carrier{i}.png"
            img.save(p)
            paths.append(str(p))
            payloads[str(p)] = payload
        bat._files = list(paths)
        bat._rel_paths = {p: Path(p).name for p in paths}
        bat._rebuild_file_tree()
        bat.operation.setCurrentIndex(0)  # 批量提取水印
        bat._sync_operation()
        bat.workers_spin.setValue(3)
        bat.resume_chk.setChecked(True)
        bat._start()
        self.assertTrue(self.pump(timeout=120, condition=lambda: not app.busy and len(bat._results) >= 3),
                        f"批量提取未完成：{len(bat._results)} 项")
        self.assertEqual(len(bat._results), 3)
        for rec in bat._results:
            self.assertEqual(rec["status"], "成功", rec.get("error"))
            self.assertEqual(rec["text"], payloads[rec["file"]])


if __name__ == "__main__":
    unittest.main()