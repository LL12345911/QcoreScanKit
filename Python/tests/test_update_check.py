"""版本更新检查算法测试（不访问网络）。"""

import unittest
from unittest import mock

from qcore_watermark.update_check import (
    RELEASES_URL,
    UpdateCheckError,
    check_for_updates,
    fetch_releases,
    is_newer_version,
    parse_version,
)


class UpdateCheckTests(unittest.TestCase):
    def test_parse_version(self):
        self.assertEqual(parse_version("v1.4.0"), (1, 4, 0))
        self.assertEqual(parse_version("1.4.0-rc1"), (1, 4, 0))
        self.assertEqual(parse_version("2"), (2,))
        with self.assertRaises(ValueError):
            parse_version("release")

    def test_is_newer_version(self):
        self.assertTrue(is_newer_version("v1.4.1", "1.4.0"))
        self.assertTrue(is_newer_version("1.10.0", "1.9.9"))
        self.assertTrue(is_newer_version("2.0", "1.9.9"))
        self.assertFalse(is_newer_version("1.4.0", "1.4.0"))
        self.assertFalse(is_newer_version("1.3.9", "1.4.0"))

    def test_check_for_updates_found_and_current(self):
        def fetcher(_url, _timeout):
            return {
                "tag_name": "v9.9.9",
                "name": "v9.9.9 Release",
                "html_url": "https://example.com/releases/9.9.9",
                "body": "  修复若干问题  ",
            }

        result = check_for_updates("1.4.0", fetcher=fetcher)
        self.assertFalse(result.error is not None)
        self.assertTrue(result.has_update)
        self.assertEqual(result.latest_version, "9.9.9")
        self.assertEqual(result.release_name, "v9.9.9 Release")
        self.assertEqual(result.release_url, "https://example.com/releases/9.9.9")
        self.assertEqual(result.notes, "修复若干问题")

        current = check_for_updates("9.9.9", fetcher=fetcher)
        self.assertFalse(current.has_update)
        self.assertEqual(current.latest_version, "9.9.9")


    def test_fetch_releases_pagination_sort_and_filter(self):
        def fetcher(url, _timeout):
            if "page=1" in url:
                return [
                    {"tag_name": "v1.2.0", "name": "1.2.0", "published_at": "2026-12-29T09:15:46Z",
                     "body": "旧版本", "html_url": "https://example.com/1.2.0"},
                    {"tag_name": "1.4.0", "name": "1.4.0", "published_at": "2026-12-31T07:00:00Z",
                     "body": "新版本", "html_url": "https://example.com/1.4.0"},
                    {"tag_name": "draft", "draft": True, "name": "草稿"},
                    {"tag_name": "invalid", "name": "无效版本"},
                ]
            return [
                {"tag_name": "1.3.0", "name": "1.3.0", "published_at": "2026-12-30T07:52:10Z",
                 "body": "中间版本"},
                {"tag_name": "1.2.0", "name": "重复版本"},
            ]

        releases = fetch_releases(fetcher=fetcher, per_page=4, max_pages=3)
        self.assertEqual([item.version for item in releases], ["1.4.0", "1.3.0", "1.2.0"])
        self.assertEqual(releases[0].published_at, "2026-12-31")
        self.assertEqual(releases[0].body, "新版本")
        self.assertEqual(releases[1].html_url, f"{RELEASES_URL}/tag/1.3.0")

    def test_fetch_releases_falls_back_to_atom_when_api_rate_limited(self):
        atom = """<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>1.4.0</title>
    <link rel="alternate" href="https://github.com/LL12345911/QcoreScanKit/releases/tag/1.4.0"/>
    <updated>2026-12-31T07:09:50Z</updated>
    <content type="html">No content.</content>
  </entry>
  <entry>
    <title>QcoreScanKit 1.3.0 Release</title>
    <link rel="alternate" href="https://github.com/LL12345911/QcoreScanKit/releases/tag/1.3.0"/>
    <updated>2026-12-30T07:55:23Z</updated>
    <content type="html">&lt;h1&gt;Qcore 1.3.0&lt;/h1&gt;&lt;p&gt;发布日期：2026-12-30&lt;/p&gt;&lt;h2&gt;版本亮点&lt;/h2&gt;&lt;ul&gt;&lt;li&gt;&lt;strong&gt;新功能&lt;/strong&gt;&lt;ul&gt;&lt;li&gt;子项&lt;/li&gt;&lt;/ul&gt;&lt;/li&gt;&lt;/ul&gt;</content>
  </entry>
</feed>"""

        def api(_url, _timeout):
            return {"message": "API rate limit exceeded"}

        releases = fetch_releases(fetcher=api, text_fetcher=lambda _u, _t: atom)
        self.assertEqual([item.version for item in releases], ["1.4.0", "1.3.0"])
        self.assertEqual(releases[0].body, "")
        self.assertEqual(releases[0].published_at, "2026-12-31")
        self.assertIn("## 版本亮点", releases[1].body)
        self.assertIn("- 新功能", releases[1].body)
        self.assertIn("  - 子项", releases[1].body)

    def test_check_for_updates_falls_back_to_atom_when_fetcher_absent(self):
        atom = """<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>9.9.9</title>
    <link rel="alternate" href="https://github.com/LL12345911/QcoreScanKit/releases/tag/9.9.9"/>
    <updated>2027-01-01T00:00:00Z</updated>
    <content type="html">&lt;p&gt;新版本说明&lt;/p&gt;</content>
  </entry>
</feed>"""
        with mock.patch("qcore_watermark.update_check._default_fetch",
                        side_effect=UpdateCheckError("GitHub API 访问频率受限")):
            result = check_for_updates("1.4.0", atom_text_fetcher=lambda _u, _t: atom)
        self.assertIsNone(result.error)
        self.assertEqual(result.latest_version, "9.9.9")
        self.assertTrue(result.has_update)
        self.assertIn("新版本说明", result.notes)

    def test_fetch_releases_errors(self):
        with self.assertRaises(UpdateCheckError):
            fetch_releases(fetcher=lambda _u, _t: {"message": "API rate limit exceeded"})
        with self.assertRaises(UpdateCheckError):
            fetch_releases(fetcher=lambda _u, _t: "bad")
        with self.assertRaises(UpdateCheckError):
            fetch_releases(fetcher=lambda _u, _t: (_ for _ in ()).throw(UpdateCheckError("network down")))

    def test_check_for_updates_errors(self):
        def failing(_url, _timeout):
            raise UpdateCheckError("network down")

        failed = check_for_updates("1.4.0", fetcher=failing)
        self.assertIsNotNone(failed.error)
        self.assertIn("network down", failed.error)
        self.assertFalse(failed.has_update)
        self.assertEqual(failed.release_url, RELEASES_URL)

        missing = check_for_updates("1.4.0", fetcher=lambda _u, _t: {"name": ""})
        self.assertIsNotNone(missing.error)
        self.assertIn("缺少版本号", missing.error)

        bad_current = check_for_updates("not-a-version",
                                        fetcher=lambda _u, _t: {"tag_name": "v2.0.0"})
        self.assertIsNotNone(bad_current.error)


if __name__ == "__main__":
    unittest.main()
