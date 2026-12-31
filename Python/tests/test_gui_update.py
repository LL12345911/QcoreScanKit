"""设置页：版本与更新 UI 测试。"""

import json
import unittest
from pathlib import Path
from unittest import mock

from tests._qt_helpers import close_app, make_app, qt_available
from qcore_watermark.update_check import UpdateCheckResult


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiUpdateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_update_gui_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def _pump(self, condition, timeout=15.0):
        import time
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.qt_app.processEvents()
            if condition():
                return True
            time.sleep(0.01)
        return bool(condition())

    def _tab(self):
        self.app._select_tab("settings")
        self.qt_app.processEvents()
        return self.app.tab_instances["settings"]

    def test_check_update_found_current_error_and_release_page(self):
        tab = self._tab()
        found = UpdateCheckResult(
            current_version="1.4.0", latest_version="9.9.9", has_update=True,
            release_url="https://example.com/releases/9.9.9", release_name="v9.9.9",
            notes="修复若干问题\n新增特性",
        )
        with mock.patch("qcore_watermark.gui.tab_about.check_for_updates", return_value=found):
            tab._check_updates()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and "发现新版本" in tab.update_status_label.text()))
        self.assertIn("9.9.9", tab.update_status_label.text())
        self.assertIn("修复若干问题", tab.update_text.toPlainText())
        self.assertIn("https://example.com/releases/9.9.9", tab.update_text.toPlainText())
        self.assertTrue(tab.check_update_btn.isEnabled())
        with mock.patch("webbrowser.open") as opener:
            tab._open_release_page()
            opener.assert_called_once_with("https://example.com/releases/9.9.9")

        latest = UpdateCheckResult(current_version="1.4.0", latest_version="1.4.0", has_update=False)
        with mock.patch("qcore_watermark.gui.tab_about.check_for_updates", return_value=latest):
            tab._check_updates()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and "已是最新版本" in tab.update_status_label.text()))
        self.assertIn("已是最新版本", tab.update_text.toPlainText())

        failed = UpdateCheckResult(current_version="1.4.0", error="检查更新失败：网络不可用")
        with mock.patch("qcore_watermark.gui.tab_about.check_for_updates", return_value=failed):
            tab._check_updates()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and "检查失败" in tab.update_status_label.text()))
        self.assertIn("网络不可用", tab.update_text.toPlainText())
        self.assertTrue(tab.check_update_btn.isEnabled())

    def test_auto_check_persisted(self):
        tab = self._tab()
        tab.auto_update_cb.setChecked(True)
        raw = json.loads(Path(self.app.config.path).read_text(encoding="utf-8"))
        self.assertTrue(raw["update"]["auto_check"])
        tab.auto_update_cb.setChecked(False)
        raw = json.loads(Path(self.app.config.path).read_text(encoding="utf-8"))
        self.assertFalse(raw["update"]["auto_check"])


if __name__ == "__main__":
    unittest.main()
