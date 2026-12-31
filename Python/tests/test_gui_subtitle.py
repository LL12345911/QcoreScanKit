"""字幕移除 GUI 页签测试。"""

import tempfile
import time
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiSubtitleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_subtitle_gui_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def _pump(self, condition, timeout=20.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.qt_app.processEvents()
            if condition():
                return True
            time.sleep(0.01)
        return bool(condition())

    def _tab(self):
        self.app._select_tab("subtitle")
        self.qt_app.processEvents()
        return self.app.tab_instances["subtitle"]

    def test_tab_registered_and_runs_image_removal(self):
        tab = self._tab()
        self.assertIn("subtitle", self.app.tab_instances)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            yy, xx = np.mgrid[0:160, 0:220].astype(np.float32)
            frame = np.stack([80 + xx / 220 * 80, 90 + yy / 160 * 70,
                              110 + (xx + yy) / 380 * 60], axis=-1).astype(np.uint8)
            frame[68:80, 50:180] = 30
            src = root / "in.png"
            dst = root / "out.png"
            Image.fromarray(frame, "RGB").save(src)
            tab.input_picker.set(str(src))
            tab.output_picker.set(str(dst))
            tab.regions_edit.setPlainText("40,60,140,36")
            tab.dilate_spin.setValue(0)
            tab.run_btn.setEnabled(True)
            tab._run()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and "处理完成" in tab.result_panel.status_label.text(),
                timeout=20))
            self.assertTrue(dst.exists())
            out = np.asarray(Image.open(dst).convert("RGB"))
            # 掩码外像素保持不变
            mask = np.zeros((160, 220), dtype=bool)
            mask[60:96, 40:180] = True
            self.assertTrue(np.array_equal(out[~mask], frame[~mask]))
            self.assertIn("处理完成", tab.result_panel.status_label.text())
            self.assertEqual(tab.result_panel.get_text(), str(dst))
            self.assertTrue(tab.run_btn.isEnabled())

    def test_drag_drop_routes_image_and_video_to_subtitle_tab(self):
        tab = self._tab()
        self.assertTrue(tab.input_picker._accept_drops)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            image = root / "sample.png"
            video = root / "sample.mp4"
            Image.fromarray(np.zeros((20, 30, 3), dtype=np.uint8), "RGB").save(image)
            video.write_bytes(b"not-a-real-video")
            # 应用级拖放：当前为字幕页，图片/视频都应填入输入路径
            self.assertTrue(self.app._on_drop_paths([str(image)]))
            self.assertEqual(tab.input_picker.get(), str(image))
            self.assertTrue(tab.on_drop_paths([str(video)]))
            self.assertEqual(tab.input_picker.get(), str(video))
            # 非媒体扩展名拒绝
            other = root / "notes.txt"
            other.write_text("x", encoding="utf-8")
            self.assertFalse(tab.on_drop_paths([str(other)]))

    def test_validation_errors_shown(self):
        tab = self._tab()
        tab.input_picker.set("")
        tab.output_picker.set("")
        tab._run()
        self.assertIn("操作失败", tab.result_panel.status_label.text())
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "in.png"
            Image.fromarray(np.zeros((60, 80, 3), dtype=np.uint8), "RGB").save(src)
            tab.input_picker.set(str(src))
            tab.output_picker.set(str(root / "out.png"))
            tab.regions_edit.setPlainText("bad-region")
            tab._run()
            self.assertIn("操作失败", tab.result_panel.status_label.text())
            self.assertIn("区域格式", tab.result_panel.hint_label.text())


if __name__ == "__main__":
    unittest.main()
