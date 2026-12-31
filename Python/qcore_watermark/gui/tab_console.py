"""脚本控制台页签（PySide6）：内置核心模块命名空间，可执行 Python 代码并保留变量与捕获输出。"""

from __future__ import annotations

import contextlib
import io
import json as json_module
import time
import traceback
from pathlib import Path
from typing import Any, Optional

import numpy as np
from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtGui import QKeySequence, QShortcut
from PySide6.QtWidgets import QComboBox, QHBoxLayout, QWidget

from .. import _carrier, api_batch, attack, blind, recovery, watermark
from ..errors import BlindWatermarkOptions, WatermarkOptions
from .common import (
    BaseTab, copy_to_clipboard, make_button, make_label, make_scroll_body, make_text_edit,
)

EXAMPLES = {
    "容量查询": (
        "from qcore_watermark import watermark, blind\n"
        "for w, h in [(600, 600), (1200, 1200), (1080, 1920), (4000, 3000)]:\n"
        "    print(f\"{w}x{h}: 扩展最大={watermark.extended_max_payload_bytes(w, h)} 字节, \"\n"
        "          f\"推荐={watermark.recommended_payload_capacity(w, h)} 字节\")\n"
        "print('600x600 分块数:', blind._block_count_for_size(600, 600))\n"
    ),
    "生成与提取（内存中）": (
        "from qcore_watermark import watermark\n"
        "payload = 'QcoreScanKit-Console'\n"
        "img = watermark.create_carrier_image(payload, 600, 600)\n"
        "res = watermark.extract(img)\n"
        "print('提取结果:', res.text if res else None)\n"
        "print('详情:', res.json_dict() if res else None)\n"
    ),
    "盲水印与自由水印": (
        "from qcore_watermark import blind\n"
        "opts = blind.default_options()\n"
        "img = blind.create_carrier_image('FixedFrame', 600, 600, opts)\n"
        "res = blind.extract(img, opts)\n"
        "print('固定帧:', res.text if res else None)\n"
        "free = blind.embed_raw_string(blind.create_blank_carrier_image(600, 600), 'FreeText', opts)\n"
        "bits = blind.raw_string_bit_count('FreeText')\n"
        "print('自由水印:', blind.extract_raw_string(free, bits, opts))\n"
    ),
    "攻击模拟": (
        "from qcore_watermark import watermark, attack\n"
        "img = watermark.create_carrier_image('AttackDemo', 800, 800)\n"
        "for name, attacked in [('bright', attack.bright(img, 1.05)),\n"
        "                        ('rotate', attack.rotate(img, 5)),\n"
        "                        ('shelter', attack.shelter(img, 0.05, 2, 7))]:\n"
        "    res = watermark.extract(attacked)\n"
        "    print(name, '->', res.text if res else None)\n"
    ),
    "JSON 容量裁剪": (
        "from qcore_watermark import watermark\n"
        "meta = {'schema': 'qcore.watermark', 'version': 1, 'traceId': '202612260001',\n"
        "        'uploadTime': '2026-12-26T12:00:00+08:00', 'app': 'QcoreScanKitDemo',\n"
        "        'companyCode': 'QC01', 'userId': 'u_1', 'extra': 'x' * 120}\n"
        "for cap in (200, 120, 80, 60):\n"
        "    fitted = watermark.compact_payload_data_fitting_capacity(meta, cap)\n"
        "    if fitted is None:\n"
        "        print(cap, '-> 无法容纳')\n"
        "    else:\n"
        "        data, truncated = fitted\n"
        "        print(cap, '->', len(data), '字节, truncated=', truncated, data.decode('utf-8'))\n"
    ),
}


class ConsoleTab(BaseTab):
    title = "脚本控制台"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._history: list[dict] = []
        self._loading_history = False
        self._build_ui()
        self._load_history()
        self._reset_namespace()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.addWidget(make_label("Python 脚本控制台", "title"))
        sub = make_label("内置 watermark / blind / attack / recovery / api_batch / Image / Path / json / np 等命名空间，"
                         "变量在多次运行间保留。", "hint")
        sub.setWordWrap(True)
        body.addWidget(sub)

        bar = QHBoxLayout()
        bar.setSpacing(8)
        bar.addWidget(make_label("插入示例：", "muted"))
        self.example_choice = QComboBox()
        self.example_choice.addItems(list(EXAMPLES.keys()))
        self.example_choice.setCurrentIndex(1)
        self.example_choice.setMinimumWidth(220)
        bar.addWidget(self.example_choice)
        self.insert_example_btn = make_button("插入示例", "secondary", self._insert_example)
        self.run_btn = make_button("运行代码", "primary", self._run_code)
        bar.addWidget(self.insert_example_btn)
        bar.addWidget(self.run_btn)
        bar.addStretch(1)
        body.addLayout(bar)

        bar2 = QHBoxLayout()
        bar2.setSpacing(8)
        self.copy_code_btn = make_button("复制代码", "secondary", self._copy_code)
        self.copy_output_btn = make_button("复制输出", "secondary", self._copy_output)
        self.clear_code_btn = make_button("清空代码", "secondary", self._clear_code)
        self.clear_output_btn = make_button("清空输出", "secondary", self._clear_output)
        self.reset_vars_btn = make_button("重置变量", "secondary", self._reset_namespace)
        for b in (self.copy_code_btn, self.copy_output_btn, self.clear_code_btn,
                  self.clear_output_btn, self.reset_vars_btn):
            bar2.addWidget(b)
        bar2.addStretch(1)
        body.addLayout(bar2)

        hist_row = QHBoxLayout()
        hist_row.setSpacing(8)
        hist_row.addWidget(make_label("运行历史：", "muted"))
        self.history_choice = QComboBox()
        self.history_choice.setMinimumWidth(380)
        self.history_choice.addItem("（暂无历史）")
        self.history_choice.currentIndexChanged.connect(self._restore_history)
        hist_row.addWidget(self.history_choice)
        hist_row.addStretch(1)
        self.var_count_label = make_label("", "muted")
        hist_row.addWidget(self.var_count_label)
        body.addLayout(hist_row)

        body.addWidget(make_label("代码（Ctrl/Cmd+Enter 运行）", "section"))
        self.code = make_text_edit("输入要运行的 Python 脚本…")
        self.code.setMinimumHeight(220)
        self.code.setLineWrapMode(self.code.LineWrapMode.NoWrap)
        self.code.setPlainText(EXAMPLES["生成与提取（内存中）"])
        body.addWidget(self.code, 1)

        body.addWidget(make_label("输出", "section"))
        self.output = make_text_edit("", readonly=True)
        self.output.setMinimumHeight(220)
        self.output.setPlainText("控制台就绪。按 Cmd/Ctrl+Enter 也可以运行代码。\n")
        body.addWidget(self.output, 1)

        for seq in ("Ctrl+Return", "Meta+Return", "Ctrl+Enter", "Meta+Enter"):
            sc = QShortcut(QKeySequence(seq), self.code)
            sc.setContext(Qt.ShortcutContext.WidgetWithChildrenShortcut)
            sc.activated.connect(self._run_code)

    # ------------------------------------------------------------------ 命名空间与历史
    def _reset_namespace(self) -> None:
        self.namespace = {
            "__name__": "__qcore_console__",
            "watermark": watermark,
            "blind": blind,
            "attack": attack,
            "recovery": recovery,
            "api_batch": api_batch,
            "_carrier": _carrier,
            "Image": Image,
            "Path": Path,
            "json": json_module,
            "np": np,
            "WatermarkOptions": WatermarkOptions,
            "BlindWatermarkOptions": BlindWatermarkOptions,
        }
        self.log("脚本控制台变量已重置（保留默认模块命名空间）")
        self._update_var_count()

    def _update_var_count(self) -> None:
        if hasattr(self, "var_count_label"):
            self.var_count_label.setText(f"当前命名空间变量：{len(getattr(self, 'namespace', {}))} 个")

    def _load_history(self) -> None:
        raw_hist = (self.config.get("console", {}) or {}).get("history", [])
        if isinstance(raw_hist, list):
            for item in raw_hist[-10:]:
                if isinstance(item, dict) and isinstance(item.get("source"), str) and item["source"].strip():
                    self._history.append(item)
        self._refresh_history_choices()

    def on_settings_reset(self) -> None:
        self._history = []
        self._refresh_history_choices()

    def _refresh_history_choices(self) -> None:
        self._loading_history = True
        try:
            self.history_choice.clear()
            values = []
            for item in reversed(self._history):
                src = item.get("source", "")
                first_line = src.strip().splitlines()[0] if src.strip() else ""
                when = item.get("time", "")
                values.append(f"{when} · {first_line[:54]}")
            if values:
                self.history_choice.addItems(values)
                self.history_choice.setCurrentIndex(0)
            else:
                self.history_choice.addItem("（暂无历史）")
        finally:
            self._loading_history = False

    def _restore_history(self, idx: int) -> None:
        if self._loading_history or idx < 0 or not self._history:
            return
        items = list(reversed(self._history))
        if idx >= len(items):
            return
        src = items[idx].get("source", "")
        if src:
            self.code.setPlainText(src)
            self.toast("已载入历史代码")

    def _record_history(self, source: str) -> None:
        self._history = [item for item in self._history if item.get("source") != source]
        self._history.append({"source": source, "time": time.strftime("%H:%M:%S")})
        self._history = self._history[-10:]
        self._refresh_history_choices()
        try:
            self.config.update_section("console", history=self._history[-10:])
            self.config.save()
        except Exception:  # noqa: BLE001
            pass

    def _insert_example(self) -> None:
        snippet = EXAMPLES.get(self.example_choice.currentText(), "")
        self.code.setPlainText(snippet)

    def _copy_code(self) -> None:
        text = self.code.toPlainText()
        if not text.strip():
            self.toast("当前没有代码可复制", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制代码", "success")

    def _copy_output(self) -> None:
        text = self.output.toPlainText().strip()
        if not text:
            self.toast("当前没有输出可复制", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制输出", "success")

    def _clear_code(self) -> None:
        self.code.clear()

    def _clear_output(self) -> None:
        self.output.clear()
        self.toast("已清空输出")

    def _append_output(self, text: str) -> None:
        cursor = self.output.textCursor()
        cursor.movePosition(cursor.MoveOperation.End)
        self.output.setTextCursor(cursor)
        self.output.insertPlainText(text)
        if text and not text.endswith("\n"):
            self.output.insertPlainText("\n")
        self.output.ensureCursorVisible()

    # ------------------------------------------------------------------ 运行
    def _run_code(self) -> None:
        source = self.code.toPlainText()
        if not source.strip():
            self.toast("请输入要运行的 Python 脚本", "warning")
            return
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成", "warning")
            return
        self._record_history(source)
        namespace = self.namespace

        def worker():
            started = time.perf_counter()
            captured = io.StringIO()
            print_lines: list[str] = []

            def console_print(*args, sep=" ", end="\n", **_kwargs):
                text = sep.join(str(a) for a in args) + end
                print_lines.append(text)

            namespace["print"] = console_print
            try:
                with contextlib.redirect_stdout(captured):
                    exec(compile(source, "<脚本控制台>", "exec"), namespace, namespace)
                stdout_text = captured.getvalue()
                if print_lines:
                    stdout_text = "".join(print_lines) + stdout_text
                result_value = namespace.get("result", None)
                return {"ok": True, "stdout": stdout_text, "has_result": "result" in namespace,
                        "result_repr": None if "result" not in namespace else repr(result_value),
                        "elapsed": time.perf_counter() - started}
            except Exception:  # noqa: BLE001
                stdout_text = captured.getvalue()
                if print_lines:
                    stdout_text = "".join(print_lines) + stdout_text
                return {"ok": False, "stdout": stdout_text, "traceback": traceback.format_exc(),
                        "elapsed": time.perf_counter() - started}

        started = self.run_task("脚本控制台", worker, on_success=self._on_run_done,
                                on_error=self._on_run_error)
        if not started:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")

    def _on_run_error(self, exc: Exception, tb: str) -> None:
        self._append_output(f"执行异常：{exc}\n{tb}")
        self.toast(f"执行异常：{exc}", "error")

    def _on_run_done(self, data: dict) -> None:
        lines = ["—" * 60]
        if data.get("stdout"):
            lines.append(data["stdout"].rstrip())
        if data.get("ok"):
            if data.get("has_result"):
                lines.append(f"result = {data['result_repr']}")
            lines.append(f"运行成功（耗时 {data.get('elapsed', 0):.3f} 秒）")
        else:
            lines.append(data.get("traceback", "运行失败"))
            if "elapsed" in data:
                lines.append(f"耗时 {data.get('elapsed', 0):.3f} 秒")
        self._append_output("\n".join(lines) + "\n")
        ok = bool(data.get("ok"))
        self.log("脚本控制台执行成功" if ok else "脚本控制台执行失败")
        self.toast("脚本运行成功" if ok else "脚本运行失败，详情见输出区", "success" if ok else "error")

    def focus_primary_path(self) -> bool:
        self.code.setFocus()
        return True

    def primary_action(self) -> None:
        self._run_code()
