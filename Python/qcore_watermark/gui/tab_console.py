"""脚本控制台页签：内置核心模块命名空间，可执行 Python 代码并保留变量与捕获输出。"""

from __future__ import annotations

import contextlib
import io
import json as json_module
import time
import traceback
from pathlib import Path

from tkinter import messagebox, ttk
import tkinter as tk

import numpy as np
from PIL import Image

from .. import _carrier, api_batch, attack, blind, recovery, watermark
from ..errors import BlindWatermarkOptions, WatermarkOptions
from .common import BaseTab, ImagePreview, ScrollableFrame, copy_to_clipboard, make_text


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

    def build(self) -> None:
        outer = ttk.Frame(self, padding=20)
        outer.pack(fill="both", expand=True)
        ttk.Label(outer, text="Python 脚本控制台", style="Title.TLabel").pack(anchor="w")
        ttk.Label(outer, text="内置 watermark / blind / attack / recovery / api_batch / Image / Path / json / np 等命名空间，"
                             "变量在多次运行间保留。",
                  style="Subtitle.TLabel", wraplength=860, justify="left").pack(anchor="w", pady=(2, 8))

        bar = ttk.Frame(outer)
        bar.pack(fill="x", pady=(0, 6))
        ttk.Label(bar, text="插入示例：").pack(side="left")
        self.example_choice = ttk.Combobox(bar, state="readonly", values=list(EXAMPLES.keys()), width=26)
        self.example_choice.current(1)
        self.example_choice.pack(side="left", padx=(4, 8))
        ttk.Button(bar, text="插入示例", command=self._insert_example).pack(side="left")
        self.run_btn = ttk.Button(bar, text="运行代码", style="Accent.TButton", command=self._run_code)
        self.run_btn.pack(side="left", padx=(12, 0))
        bar2 = ttk.Frame(outer)
        bar2.pack(fill="x", pady=(0, 8))
        for text, cmd in (
            ("复制代码", self._copy_code),
            ("复制输出", self._copy_output),
            ("清空代码", self._clear_code),
            ("清空输出", self._clear_output),
            ("重置变量", self._reset_namespace),
        ):
            ttk.Button(bar2, text=text, style="Small.TButton", command=cmd).pack(side="left", padx=(0, 8))

        hist_row = ttk.Frame(outer)
        hist_row.pack(fill="x", pady=(0, 6))
        ttk.Label(hist_row, text="运行历史：").pack(side="left")
        self.history_choice = ttk.Combobox(hist_row, state="readonly", width=42, values=[])
        self.history_choice.pack(side="left", padx=(4, 6))
        self.history_choice.set("（暂无历史）")
        self.history_choice.bind("<<ComboboxSelected>>", lambda *_: self._restore_history())
        self.var_count_var = tk.StringVar(value="")
        ttk.Label(hist_row, textvariable=self.var_count_var, style="Muted.TLabel").pack(side="right")
        self._history: list[dict] = []
        if self.config is not None:
            raw_hist = (self.config.get("console", {}) or {}).get("history", [])
            if isinstance(raw_hist, list):
                for item in raw_hist[-10:]:
                    if isinstance(item, dict) and isinstance(item.get("source"), str) and item["source"].strip():
                        self._history.append(item)
        self._refresh_history_choices()

        ttk.Label(outer, text="代码", style="Section.TLabel").pack(anchor="w")
        self.code = make_text(outer, self.theme, height=12, wrap="none")
        self.code.pack(fill="both", expand=True, pady=(4, 8))
        self.code.insert("1.0", EXAMPLES["生成与提取（内存中）"])

        ttk.Label(outer, text="输出", style="Section.TLabel").pack(anchor="w")
        self.output = make_text(outer, self.theme, height=12, log=True, wrap="word")
        self.output.pack(fill="both", expand=True, pady=(4, 0))
        self.output.insert("1.0", "控制台就绪。按 Cmd/Ctrl+Enter 也可以运行代码。\n")
        self.code.bind("<Command-Return>", lambda _e: (self._run_code(), "break")[1])
        self.code.bind("<Control-Return>", lambda _e: (self._run_code(), "break")[1])

        self.primary_action = self._run_code
        self._reset_namespace()

    def _reset_namespace(self):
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

    def _update_var_count(self):
        if hasattr(self, "var_count_var"):
            self.var_count_var.set(f"当前命名空间变量：{len(getattr(self, 'namespace', {}))} 个")

    def _insert_example(self):
        snippet = EXAMPLES.get(self.example_choice.get(), "")
        self.code.delete("1.0", "end")
        self.code.insert("1.0", snippet)

    def _copy_code(self):
        text = self.code.get("1.0", "end-1c")
        if not text.strip():
            self.toast("当前没有代码可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制代码", kind="success")

    def _copy_output(self):
        text = self.output.get("1.0", "end-1c").strip()
        if not text:
            self.toast("当前没有输出可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制输出", kind="success")

    def _clear_code(self):
        self.code.delete("1.0", "end")

    def _clear_output(self):
        self.output.delete("1.0", "end")
        self.toast("已清空输出")

    def _refresh_history_choices(self):
        if not hasattr(self, "history_choice"):
            return
        values = []
        for item in reversed(self._history):
            src = item.get("source", "")
            first_line = src.strip().splitlines()[0] if src.strip() else ""
            when = item.get("time", "")
            values.append(f"{when} · {first_line[:54]}")
        self.history_choice.configure(values=values or ["（暂无历史）"])
        self.history_choice.set(values[0] if values else "（暂无历史）")

    def _restore_history(self):
        idx = self.history_choice.current()
        if idx < 0 or not self._history:
            return
        item = list(reversed(self._history))[idx]
        src = item.get("source", "")
        if src:
            self.code.delete("1.0", "end")
            self.code.insert("1.0", src)
            self.toast("已载入历史代码")

    def _record_history(self, source: str):
        self._history = [item for item in self._history if item.get("source") != source]
        self._history.append({"source": source, "time": time.strftime("%H:%M:%S")})
        self._history = self._history[-10:]
        self._refresh_history_choices()
        if self.config is not None:
            self.config.update_section("console", history=self._history[-10:])
            self.config.save()

    def _append_output(self, text: str):
        self.output.insert("end", text)
        if text and not text.endswith("\n"):
            self.output.insert("end", "\n")
        self.output.see("end")

    def _run_code(self):
        source = self.code.get("1.0", "end-1c")
        if not source.strip():
            self.toast("请输入要运行的 Python 脚本", kind="warning")
            return
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成", kind="warning")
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
            self.toast("已有后台任务正在运行，请等待完成或取消", kind="warning")

    def _on_run_error(self, exc: Exception, tb: str):
        self._append_output(f"执行异常：{exc}\n{tb}")
        self.toast(f"执行异常：{exc}", kind="error")

    def _on_run_done(self, data: dict):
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
        self.toast("脚本运行成功" if ok else "脚本运行失败，详情见输出区",
                   kind="success" if ok else "error")