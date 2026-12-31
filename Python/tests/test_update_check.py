"""版本更新检查算法测试（不访问网络）。"""

import unittest

from qcore_watermark.update_check import (
    RELEASES_URL,
    UpdateCheckError,
    check_for_updates,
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
