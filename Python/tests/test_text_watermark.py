"""P1/P2 纯文本盲水印（零宽字符载体）测试。"""

import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

from qcore_watermark.cli import main as cli_main
from qcore_watermark.text import (
    DEFAULT_MARKER_ONE,
    DEFAULT_MARKER_ZERO,
    TextWatermarkOptions,
    embed_text,
    extract_text,
    remove_text_watermark,
)


class TextWatermarkTests(unittest.TestCase):
    def test_roundtrip_text_and_binary(self):
        original = "你好，Qcore 文本盲水印！Hello 2026 🚀\n第二行内容。"
        for payload in ("普通文本-watermark", "中文载荷✓", b"", b"\x00\x01\xff\xfe binary"):
            with self.subTest(payload=payload):
                embedded = embed_text(original, payload, TextWatermarkOptions(password="p@ss"))
                self.assertNotEqual(embedded, original)
                result = extract_text(embedded, TextWatermarkOptions(password="p@ss"))
                self.assertIsNotNone(result)
                expected = payload.encode("utf-8") if isinstance(payload, str) else payload
                self.assertEqual(result.payload, expected)
                self.assertEqual(result.frame_version, 1)
                self.assertEqual(remove_text_watermark(embedded), original)

    def test_wrong_password_and_plain_text_do_not_false_positive(self):
        embedded = embed_text("plain text", "secret", TextWatermarkOptions(password="right"))
        self.assertIsNone(extract_text(embedded, TextWatermarkOptions(password="wrong")))
        self.assertIsNone(extract_text("just a normal sentence with no markers"))
        self.assertIsNone(extract_text(f"普通文本里含{DEFAULT_MARKER_ZERO}和{DEFAULT_MARKER_ONE}字符"))
        self.assertIsNone(extract_text(DEFAULT_MARKER_ZERO * 300))

    def test_position_start_middle_end_auto(self):
        original = "abcdefghijklmnopqrstuvwxyz"
        for position in ("start", "end", 5, 100, "auto"):
            with self.subTest(position=position):
                opts = TextWatermarkOptions(position=position)
                embedded = embed_text(original, "pos-test", opts)
                result = extract_text(embedded, opts)
                self.assertIsNotNone(result)
                self.assertEqual(result.payload, b"pos-test")
                self.assertEqual(remove_text_watermark(embedded), original)

    def test_repeat_redundancy_survives_partial_damage(self):
        original = "这是一段用于冗余副本测试的较长文本。" * 6
        opts = TextWatermarkOptions(password=b"key", repeat=3)
        embedded = embed_text(original, "redundant-payload", opts)
        # 每个副本独占一个连续零宽段。
        runs = []
        current = []
        for ch in embedded:
            if ch in (DEFAULT_MARKER_ZERO, DEFAULT_MARKER_ONE):
                current.append(ch)
            elif current:
                runs.append("".join(current))
                current = []
        if current:
            runs.append("".join(current))
        self.assertEqual(len(runs), 3)
        # 破坏第一个副本（插入普通字符导致该副本帧损坏）。
        first = embedded.index(runs[0])
        damaged = embedded[:first + 8] + "X" + embedded[first + 8:]
        result = extract_text(damaged, opts)
        self.assertIsNotNone(result)
        self.assertEqual(result.payload, b"redundant-payload")
        # 单副本被局部破坏时应拒绝。
        single = embed_text(original, "redundant-payload", TextWatermarkOptions(password=b"key"))
        pos = single.index(DEFAULT_MARKER_ZERO)
        broken = single[:pos + 5] + "X" + single[pos + 5:]
        self.assertIsNone(extract_text(broken, TextWatermarkOptions(password=b"key")))

    def test_tampered_frame_rejected(self):
        embedded = embed_text("tamper check", "payload", TextWatermarkOptions(password="k"))
        idx = embedded.index(DEFAULT_MARKER_ZERO) if DEFAULT_MARKER_ZERO in embedded \
            else embedded.index(DEFAULT_MARKER_ONE)
        flipped = embedded[:idx] + (
            DEFAULT_MARKER_ONE if embedded[idx] == DEFAULT_MARKER_ZERO else DEFAULT_MARKER_ZERO
        ) + embedded[idx + 1:]
        self.assertIsNone(extract_text(flipped, TextWatermarkOptions(password="k")))

    def test_copy_paste_json_csv_and_surrounding_edits(self):
        original = "第一行原文\nsecond line"
        embedded = embed_text(original, "copy-safe", TextWatermarkOptions(password="pw"))
        for transformed in (
            "前缀 " + embedded + " 后缀",
            json.loads(json.dumps({"text": embedded}))["text"],
            '"' + embedded.replace('"', '""') + '"',
        ):
            result = extract_text(transformed, TextWatermarkOptions(password="pw"))
            self.assertIsNotNone(result)
            self.assertEqual(result.payload, b"copy-safe")

    def test_reembed_is_idempotent_and_replaces_payload(self):
        original = "re-embed test text"
        first = embed_text(original, "one", TextWatermarkOptions(password="p"))
        again = embed_text(first, "one", TextWatermarkOptions(password="p"))
        self.assertEqual(first, again)
        replaced = embed_text(first, "two", TextWatermarkOptions(password="p"))
        result = extract_text(replaced, TextWatermarkOptions(password="p"))
        self.assertIsNotNone(result)
        self.assertEqual(result.payload, b"two")
        self.assertEqual(remove_text_watermark(replaced), original)

    def test_invalid_options_and_short_text(self):
        with self.assertRaises(ValueError):
            embed_text("abc", "x", TextWatermarkOptions(marker_zero="a", marker_one="a"))
        with self.assertRaises(ValueError):
            embed_text("abc", "x", TextWatermarkOptions(marker_zero="ab"))
        with self.assertRaises(ValueError):
            embed_text("abc", "x", TextWatermarkOptions(repeat=0))
        with self.assertRaises(ValueError):
            embed_text("", "x", TextWatermarkOptions(repeat=3))

    def test_default_markers_and_overhead(self):
        payload = "hello"
        embedded = embed_text("text", payload)
        expected_bits = (30 + len(payload.encode("utf-8"))) * 8
        self.assertEqual(len(embedded) - 4, expected_bits)
        self.assertIn(DEFAULT_MARKER_ZERO, embedded)
        self.assertEqual(extract_text(embedded).payload, payload.encode("utf-8"))


class TextWatermarkCliTests(unittest.TestCase):
    def _run(self, argv):
        out = io.StringIO()
        err = io.StringIO()
        try:
            with redirect_stdout(out), redirect_stderr(err):
                code = cli_main(argv)
        except SystemExit as exc:
            code = int(exc.code)
        return code, out.getvalue(), err.getvalue()

    def test_cli_embed_extract_remove_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "input.txt"
            embedded = root / "embedded.txt"
            extracted = root / "payload.bin"
            cleaned = root / "cleaned.txt"
            original = "CLI 文本水印原文\n第二行"
            src.write_text(original, encoding="utf-8")

            code, out, err = self._run([
                "text-embed", str(src), "cli-secret", "-o", str(embedded),
                "--password", "pw", "--repeat", "2", "--position", "start",
            ])
            self.assertEqual(code, 0, err)
            self.assertIn("已生成", out)
            encoded = embedded.read_text(encoding="utf-8")
            self.assertNotEqual(encoded, original)

            code, out, err = self._run(["text-extract", str(embedded), "--password", "pw"])
            self.assertEqual(code, 0, err)
            self.assertEqual(out.strip(), "cli-secret")

            code, out, err = self._run([
                "text-extract", str(embedded), "--password", "pw",
                "--json", "-o", str(extracted),
            ])
            self.assertEqual(code, 0, err)
            payload = json.loads(out)
            self.assertTrue(payload["success"])
            self.assertEqual(payload["payload_text"], "cli-secret")
            self.assertEqual(extracted.read_bytes(), b"cli-secret")

            code, out, err = self._run(["text-extract", str(embedded), "--password", "bad"])
            self.assertEqual(code, 1)
            self.assertIn("未检测到", out)

            code, out, err = self._run(["text-remove", str(embedded), "-o", str(cleaned)])
            self.assertEqual(code, 0, err)
            self.assertEqual(cleaned.read_text(encoding="utf-8"), original)

    def test_cli_rejects_invalid_position_and_short_repeat(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "input.txt"
            src.write_text("短文本", encoding="utf-8")
            code, _out, err = self._run([
                "text-embed", str(src), "x", "-o", str(root / "out.txt"),
                "--position", "middle",
            ])
            self.assertEqual(code, 2)
            self.assertIn("position", err)
            code, _out, err = self._run([
                "text-embed", str(src), "x", "-o", str(root / "out.txt"), "--repeat", "9",
            ])
            self.assertEqual(code, 2)
            self.assertIn("文本过短", err)


if __name__ == "__main__":
    unittest.main()
