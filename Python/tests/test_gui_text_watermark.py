"""文本水印 GUI 页签的嵌入/提取与错误处理测试。"""

import unittest

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiTextWatermarkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_text_gui_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def _tab(self):
        self.app._select_tab("text")
        self.qt_app.processEvents()
        return self.app.tab_instances["text"]

    def test_embed_extract_wrong_password_and_clear(self):
        tab = self._tab()
        self.assertIn("text", self.app.tab_instances)
        original = "这是 GUI 文本水印测试原文。\nSecond line."
        tab.original_text.setPlainText(original)
        tab.payload_edit.setPlainText("GUI-secret-2026")
        tab.password_edit.setText("pw")
        tab.repeat_spin.setValue(1)
        tab.position_combo.setCurrentIndex(0)
        tab._embed()
        embedded = tab.watermarked_text.toPlainText()
        self.assertNotEqual(embedded, original)
        self.assertIn("\u2060", embedded)
        self.assertIn("嵌入成功", tab.result_panel.status_label.text())

        tab._extract()
        self.assertEqual(tab.result_panel.get_text(), "GUI-secret-2026")
        self.assertIn("提取成功", tab.result_panel.status_label.text())

        tab.password_edit.setText("wrong")
        tab._extract()
        self.assertIn("未检测到", tab.result_panel.status_label.text())
        self.assertEqual(tab.result_panel.get_text(), "")

        tab.password_edit.setText("pw")
        tab._extract()
        self.assertEqual(tab.result_panel.get_text(), "GUI-secret-2026")

        tab._clear()
        self.assertEqual(tab.original_text.toPlainText(), "")
        self.assertEqual(tab.watermarked_text.toPlainText(), "")
        self.assertIn("就绪", tab.result_panel.status_label.text())

    def test_redundant_copies_survive_partial_damage(self):
        tab = self._tab()
        original = "用于 GUI 冗余副本测试的较长文本内容。" * 5
        tab.original_text.setPlainText(original)
        tab.payload_edit.setPlainText("GUI-redundant")
        tab.password_edit.setText("")
        tab.repeat_spin.setValue(3)
        tab._embed()
        embedded = tab.watermarked_text.toPlainText()
        runs = []
        current = []
        for char in embedded:
            if char in ("\u2060", "\ufeff"):
                current.append(char)
            elif current:
                runs.append("".join(current))
                current = []
        if current:
            runs.append("".join(current))
        self.assertEqual(len(runs), 3)
        # 破坏第一份副本后仍能从其余副本恢复。
        first = embedded.index(runs[0])
        damaged = embedded[:first + 8] + "X" + embedded[first + 8:]
        tab.watermarked_text.setPlainText(damaged)
        tab._extract()
        self.assertEqual(tab.result_panel.get_text(), "GUI-redundant")
        self.assertIn("提取成功", tab.result_panel.status_label.text())

    def test_empty_inputs_show_errors(self):
        tab = self._tab()
        tab.original_text.clear()
        tab.payload_edit.clear()
        tab._embed()
        self.assertIn("操作失败", tab.result_panel.status_label.text())
        tab.original_text.setPlainText("text")
        tab._embed()
        self.assertIn("操作失败", tab.result_panel.status_label.text())
        tab.payload_edit.setPlainText("secret")
        tab.watermarked_text.clear()
        tab._extract()
        self.assertIn("操作失败", tab.result_panel.status_label.text())


if __name__ == "__main__":
    unittest.main()
