"""文本水印页签：使用不可见零宽字符在纯文本中嵌入与提取盲水印。"""

from __future__ import annotations

from typing import Any, Optional

from PySide6.QtGui import QGuiApplication
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QGridLayout, QHBoxLayout, QLineEdit, QSpinBox, QWidget,
)

from ..text import (
    DEFAULT_MARKER_ONE,
    DEFAULT_MARKER_ZERO,
    TextWatermarkOptions,
    embed_text,
    extract_text,
)
from .common import (
    BaseTab, Card, ResultPanel, copy_to_clipboard, make_button, make_label,
    make_scroll_body, make_text_edit,
)

TIP_TEXT = (
    "提示\n"
    "• 使用不可见零宽字符（U+2060 / U+FEFF）承载水印，文本外观不变。\n"
    "• 提取需使用与嵌入相同的密码；部分 Markdown、网页或聊天软件可能剥离零宽字符，请用复制粘贴保留。\n"
    "• 冗余副本 > 1 时会在文本中分散写入多份，局部编辑破坏其中一份仍可从其余副本恢复。"
)


class TextTab(BaseTab):
    title = "文本水印"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._build_ui()
        self._update_status()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.setSpacing(12)

        # 卡片一：原文、载荷与参数
        input_card = Card("原文与嵌入参数")
        input_card.body.addWidget(make_label("原始文本", "muted"))
        self.original_text = make_text_edit(
            "输入需要保护的原始文本（支持中文、Emoji 等）", readonly=False)
        self.original_text.setMinimumHeight(130)
        self.original_text.textChanged.connect(self._update_status)
        input_card.body.addWidget(self.original_text)

        input_card.body.addWidget(make_label("水印载荷（文本）", "muted"))
        self.payload_edit = make_text_edit("输入要隐藏的水印内容", readonly=False)
        self.payload_edit.setMinimumHeight(60)
        self.payload_edit.textChanged.connect(self._update_status)
        input_card.body.addWidget(self.payload_edit)

        grid = QGridLayout()
        grid.setHorizontalSpacing(10)
        grid.setVerticalSpacing(8)
        grid.addWidget(make_label("密码（可选）", "muted"), 0, 0)
        self.password_edit = QLineEdit()
        self.password_edit.setPlaceholderText("提取时需使用相同密码；留空表示无密码")
        self.password_edit.setEchoMode(QLineEdit.EchoMode.Password)
        grid.addWidget(self.password_edit, 0, 1)

        grid.addWidget(make_label("插入位置", "muted"), 1, 0)
        self.position_combo = QComboBox()
        self.position_combo.addItem("末尾", "end")
        self.position_combo.addItem("开头", "start")
        self.position_combo.addItem("随机位置", "auto")
        self.position_combo.setToolTip("冗余副本 > 1 时会忽略该选项，在文本中均匀分散插入")
        grid.addWidget(self.position_combo, 1, 1)

        grid.addWidget(make_label("冗余副本", "muted"), 2, 0)
        self.repeat_spin = QSpinBox()
        self.repeat_spin.setRange(1, 9)
        self.repeat_spin.setValue(1)
        self.repeat_spin.setSuffix(" 份")
        self.repeat_spin.setToolTip("多份副本分散写入文本，容忍局部编辑破坏部分副本")
        grid.addWidget(self.repeat_spin, 2, 1)

        self.strip_cb = QCheckBox("嵌入前清理已有零宽标记（U+2060 / U+FEFF）")
        self.strip_cb.setChecked(True)
        self.strip_cb.setToolTip("开启后重复嵌入会先移除旧的标记字符，避免累积；原文本若本身包含这些字符会被清除")
        grid.addWidget(self.strip_cb, 3, 1)
        grid.setColumnStretch(1, 1)
        input_card.body.addLayout(grid)

        btn_row = QHBoxLayout()
        self.embed_btn = make_button("嵌入文本水印", "primary", self._embed)
        self.paste_btn = make_button("粘贴剪贴板到原文", "secondary", self._paste_original)
        self.clear_btn = make_button("清空", "ghost", self._clear)
        btn_row.addWidget(self.embed_btn)
        btn_row.addWidget(self.paste_btn)
        btn_row.addWidget(self.clear_btn)
        btn_row.addStretch(1)
        input_card.body.addLayout(btn_row)

        tip = make_label(TIP_TEXT, "hint")
        tip.setWordWrap(True)
        input_card.body.addWidget(tip)
        body.addWidget(input_card)

        # 卡片二：含水印文本 / 待提取文本
        output_card = Card("含水印文本 / 待提取文本")
        self.watermarked_text = make_text_edit(
            "嵌入结果会显示在这里；也可以把收到的文本粘贴到这里后点击“提取水印”", readonly=False)
        self.watermarked_text.setMinimumHeight(150)
        self.watermarked_text.textChanged.connect(self._update_status)
        output_card.body.addWidget(self.watermarked_text)

        out_row = QHBoxLayout()
        self.copy_btn = make_button("复制含水印文本", "secondary", self._copy_watermarked)
        self.paste_extract_btn = make_button("粘贴待提取文本", "secondary", self._paste_watermarked)
        self.extract_btn = make_button("提取水印", "primary", self._extract)
        out_row.addWidget(self.copy_btn)
        out_row.addWidget(self.paste_extract_btn)
        out_row.addWidget(self.extract_btn)
        out_row.addStretch(1)
        output_card.body.addLayout(out_row)
        body.addWidget(output_card)

        self.result_panel = ResultPanel(
            self, height=110, show_copy=True,
            placeholder="提取结果将显示在这里", copy_text="复制提取结果")
        body.addWidget(self.result_panel)
        body.addStretch(1)

    # ------------------------------------------------------------------ 辅助
    def _options(self) -> TextWatermarkOptions:
        return TextWatermarkOptions(
            password=self.password_edit.text(),
            position=self.position_combo.currentData(),
            repeat=int(self.repeat_spin.value()),
            strip_existing=bool(self.strip_cb.isChecked()),
        )

    def _update_status(self, *_args) -> None:
        if not hasattr(self, "result_panel"):
            return
        original_len = len(self.original_text.toPlainText())
        output_len = len(self.watermarked_text.toPlainText())
        self.result_panel.set_note(f"原文 {original_len} 字符 · 水印文本 {output_len} 字符")

    def _show_error(self, message: str) -> None:
        self.result_panel.set_status("error", "操作失败")
        self.result_panel.set_hint(message)
        self.toast(message, "error")

    # ------------------------------------------------------------------ 操作
    def _embed(self) -> None:
        original = self.original_text.toPlainText()
        payload = self.payload_edit.toPlainText()
        if not original:
            self._show_error("请先输入原始文本")
            return
        if not payload:
            self._show_error("请输入水印载荷")
            return
        try:
            options = self._options()
            embedded = embed_text(original, payload, options)
        except Exception as exc:  # noqa: BLE001
            self._show_error(f"嵌入失败：{exc}")
            return
        self.watermarked_text.setPlainText(embedded)
        markers = (
            embedded.count(DEFAULT_MARKER_ZERO)
            + embedded.count(DEFAULT_MARKER_ONE)
        )
        self.result_panel.set_status("success", "嵌入成功")
        self.result_panel.set_result("")
        self.result_panel.set_details([
            ("原始字符数", str(len(original))),
            ("输出字符数", str(len(embedded))),
            ("不可见标记数", str(markers)),
            ("冗余副本数", str(options.repeat)),
        ])
        self.result_panel.set_hint(
            "请通过复制粘贴保留不可见字符；部分 Markdown/编辑器会剥离零宽字符。")
        self.toast("已嵌入文本水印，可点击“复制含水印文本”", "success")

    def _extract(self) -> None:
        text = self.watermarked_text.toPlainText()
        if not text:
            self._show_error("请先粘贴或嵌入含水印文本")
            return
        try:
            result = extract_text(text, self._options())
        except Exception as exc:  # noqa: BLE001
            self._show_error(f"提取失败：{exc}")
            return
        if result is None:
            self.result_panel.set_status("warning", "未检测到有效水印")
            self.result_panel.set_result("")
            self.result_panel.set_details([])
            self.result_panel.set_hint(
                "请确认密码与嵌入时一致，且文本未丢失不可见零宽字符。")
            self.toast("未检测到有效文本水印或密码错误", "error")
            return
        payload = result.payload
        try:
            display = payload.decode("utf-8")
            payload_kind = "文本"
        except UnicodeDecodeError:
            display = payload.hex()
            payload_kind = "二进制（hex）"
        self.result_panel.set_status("success", "提取成功")
        self.result_panel.set_result(display)
        self.result_panel.set_details([
            ("载荷类型", payload_kind),
            ("载荷字节数", str(len(payload))),
            ("帧版本", str(result.frame_version)),
            ("置信度", f"{result.confidence:.2f}"),
        ])
        self.result_panel.set_hint("")
        self.toast("提取成功", "success")

    def _clipboard_text(self) -> str:
        clipboard = QGuiApplication.clipboard()
        return clipboard.text() if clipboard is not None else ""

    def _paste_original(self) -> None:
        text = self._clipboard_text()
        if not text:
            self.toast("剪贴板为空", "warning")
            return
        self.original_text.setPlainText(text)

    def _paste_watermarked(self) -> None:
        text = self._clipboard_text()
        if not text:
            self.toast("剪贴板为空", "warning")
            return
        self.watermarked_text.setPlainText(text)

    def _copy_watermarked(self) -> None:
        text = self.watermarked_text.toPlainText()
        if not text:
            self.toast("没有可复制的文本", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制含水印文本", "success")

    def _clear(self) -> None:
        self.original_text.clear()
        self.payload_edit.clear()
        self.watermarked_text.clear()
        self.result_panel.set_status("idle", "就绪")
        self.result_panel.set_result("")
        self.result_panel.set_details([])
        self.result_panel.set_hint("")
        self._update_status()
