"""关于页各版本更新内容展示与 GitHub Releases 同步测试。"""

from __future__ import annotations

import time
import unittest
from unittest import mock

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiAboutChangelogTests(unittest.TestCase):
    def setUp(self):
        self.qt_app, self.app, self.tmp, self.tmp_path, self.plugin_dir = make_app("qcore_gui_about_")
        self.app.show()
        self.qt_app.processEvents()

    def tearDown(self):
        close_app(self.qt_app, self.app, self.tmp)

    def _pump(self, condition, timeout: float = 15.0) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.qt_app.processEvents()
            if condition():
                for _ in range(4):
                    self.qt_app.processEvents()
                return True
            time.sleep(0.01)
        self.qt_app.processEvents()
        return bool(condition())

    def test_about_page_lists_every_version_changelog(self):
        from qcore_watermark import __version__
        from qcore_watermark.changelog import VERSION_HISTORY
        from qcore_watermark.gui.tab_about import AboutTab
        from PySide6.QtWidgets import QLabel

        about = self.app.tab_instances["about"]
        self.assertIsInstance(about, AboutTab)
        self.assertTrue(hasattr(about, "changelog_card"))
        self.assertTrue(hasattr(about, "sync_releases_btn"))
        entries = about.changelog_entries
        self.assertEqual([item["version"] for item in entries],
                         [str(entry["version"]) for entry in VERSION_HISTORY])
        self.assertIn(__version__, [item["version"] for item in entries])
        self.assertEqual(entries[0]["version"], __version__)
        self.assertTrue(all(item["source"] == "内置记录" for item in entries))

        first_texts = [label.text() for label in entries[0]["widget"].findChildren(QLabel)]
        self.assertTrue(any(__version__ in text for text in first_texts))
        self.assertTrue(any(entries[0]["items"][0] in text for text in first_texts))

    def test_sync_releases_merges_online_and_keeps_local_fallback(self):
        from qcore_watermark.update_check import ReleaseInfo
        from PySide6.QtWidgets import QLabel

        about = self.app.tab_instances["about"]
        releases = [
            ReleaseInfo(
                version="9.9.9",
                name="v9.9.9",
                published_at="2027-01-01",
                body="# v9.9.9\n\n## 新增\n- **线上新功能**\n  - 子项 `abc`\n\n## 修复\n- 修复问题",
                html_url="https://example.com/releases/9.9.9",
            ),
            ReleaseInfo(
                version="1.3.0",
                name="1.3.0",
                published_at="2026-12-30",
                body="## 线上更新\n- 来自 GitHub 的 1.3.0 内容",
                html_url="https://example.com/releases/1.3.0",
            ),
        ]
        with mock.patch("qcore_watermark.gui.tab_about.fetch_releases", return_value=releases):
            about._sync_releases()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and not about._releases_syncing
                and "已从 GitHub Releases 同步 2 个版本" in about.changelog_status_label.text()))
        self.assertTrue(about.sync_releases_btn.isEnabled())
        versions = [item["version"] for item in about.changelog_entries]
        self.assertEqual(versions, ["9.9.9", "1.4.0", "1.3.0", "1.2.0", "1.0.0"])
        by_version = {item["version"]: item for item in about.changelog_entries}
        self.assertEqual(by_version["9.9.9"]["source"], "GitHub Releases")
        self.assertTrue(any("• 线上新功能" == line for line in by_version["9.9.9"]["items"]))
        self.assertTrue(any("子项 abc" in line for line in by_version["9.9.9"]["items"]))
        self.assertEqual(by_version["1.3.0"]["source"], "GitHub Releases")
        self.assertEqual(by_version["1.3.0"]["date"], "2026-12-30")
        self.assertTrue(any("来自 GitHub 的 1.3.0 内容" in line for line in by_version["1.3.0"]["items"]))
        self.assertEqual(by_version["1.4.0"]["source"], "内置记录")
        self.assertIn("其余 3 个版本显示内置记录", about.changelog_status_label.text())
        self.assertTrue(about.open_releases_page_btn.isEnabled())

        texts = [label.text() for label in about.changelog_card.findChildren(QLabel)]
        self.assertTrue(any("线上新功能" in text for text in texts))

    def test_sync_releases_failure_keeps_local_entries(self):
        from qcore_watermark.update_check import UpdateCheckError

        about = self.app.tab_instances["about"]
        before = [item["version"] for item in about.changelog_entries]
        with mock.patch("qcore_watermark.gui.tab_about.fetch_releases",
                        side_effect=UpdateCheckError("网络不可用")):
            about._sync_releases()
            self.assertTrue(self._pump(
                lambda: not self.app.busy and not about._releases_syncing
                and "同步 GitHub Releases 失败" in about.changelog_status_label.text()))
        self.assertIn("网络不可用", about.changelog_status_label.text())
        self.assertIn("保留内置版本记录", about.changelog_status_label.text())
        self.assertEqual([item["version"] for item in about.changelog_entries], before)
        self.assertTrue(all(item["source"] == "内置记录" for item in about.changelog_entries))
        self.assertTrue(about.sync_releases_btn.isEnabled())


if __name__ == "__main__":
    unittest.main()
