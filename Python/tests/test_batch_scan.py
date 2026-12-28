"""批量处理目录/图片选择与递归扫描工具测试（无需 Tk 窗口）。"""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from qcore_watermark.gui.chooser import (
    directory_image_entries,
    merge_entries,
    scan_directory_images,
    selection_entries,
)


class BatchScanTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="qcore_batch_scan_")
        self.root = Path(self.tmp.name) / "photos"
        (self.root / "2026" / "deep").mkdir(parents=True)
        (self.root / ".hidden").mkdir()
        (self.root / "__pycache__").mkdir()
        for rel in ("a.png", "B.JPG", "note.txt", "2026/c.jpeg",
                    "2026/deep/d.tiff", ".hidden/e.png", "__pycache__/f.png"):
            p = self.root / rel
            p.write_bytes(b"img")

    def tearDown(self):
        self.tmp.cleanup()

    def test_scan_directory_images_recursive(self):
        files = scan_directory_images(self.root, recursive=True)
        rels = [p.relative_to(self.root.resolve()).as_posix() for p in files]
        self.assertEqual(rels, ["a.png", "B.JPG", "2026/c.jpeg", "2026/deep/d.tiff"])
        top_only = scan_directory_images(self.root, recursive=False)
        self.assertEqual([p.name for p in top_only], ["a.png", "B.JPG"])

    def test_directory_image_entries_preserve_root_and_subdirs(self):
        entries = directory_image_entries(self.root, recursive=True)
        self.assertEqual([rel for _abs, rel in entries], [
            "photos/a.png", "photos/B.JPG", "photos/2026/c.jpeg", "photos/2026/deep/d.tiff",
        ])
        for abs_path, _rel in entries:
            self.assertTrue(Path(abs_path).is_absolute())
            self.assertTrue(Path(abs_path).exists())

    def test_selection_entries_supports_dirs_and_images_with_dedupe(self):
        direct_image = self.root / "a.png"
        outside = Path(self.tmp.name) / "standalone.webp"
        outside.write_bytes(b"img")
        nested_dir = self.root / "2026"
        entries = selection_entries([
            (str(direct_image), False),
            (str(nested_dir), True),
            (str(outside), False),
            (str(self.root / "note.txt"), False),
        ], recursive=True)
        rels = [rel for _abs, rel in entries]
        self.assertEqual(rels, ["2026/c.jpeg", "2026/deep/d.tiff", "a.png", "standalone.webp"])

    def test_selection_entries_dedupes_dir_and_inner_file(self):
        entries = selection_entries([
            (str(self.root), True),
            (str(self.root / "2026" / "c.jpeg"), False),
        ], recursive=True)
        self.assertEqual(len(entries), 4)
        self.assertEqual(sum(1 for _abs, rel in entries if rel.endswith("c.jpeg")), 1)

    def test_merge_entries_and_non_recursive_dir(self):
        mapping: dict[str, str] = {}
        first, added1 = merge_entries(mapping, [(str(self.root / "a.png"), "a.png")])
        self.assertEqual(added1, 1)
        self.assertEqual(first[0][1], "a.png")
        _second, added2 = merge_entries(mapping, [(str(self.root / "a.png"), "dup.png")])
        self.assertEqual(added2, 0)
        entries = directory_image_entries(self.root / "2026", recursive=False)
        self.assertEqual([rel for _abs, rel in entries], ["2026/c.jpeg"])


if __name__ == "__main__":
    unittest.main()
