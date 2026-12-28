"""接口批量提取页签：请求接口、解析分页与图片 URL 字段、下载图片并提取水印。"""

from __future__ import annotations

import csv
import json
import shutil
import tempfile
from pathlib import Path
from typing import Optional

from tkinter import filedialog, ttk
import tkinter as tk

from .. import api_batch
from ..api_batch import ApiBatchConfig, ApiBatchError
from .common import (
    BaseTab, ImagePreview, ResultPanel, ScrollableFrame, copy_to_clipboard, format_bytes,
    make_text, middle_ellipsis, open_path_external, parse_float, parse_int, reveal_path_external,
)


PAGINATION_MODES = [
    ("auto", "自动（占位符 / 查询参数）"),
    ("template", "占位符 {page} / {page_size}"),
    ("query", "查询参数（page / page_size）"),
    ("none", "不分页（仅起始页）"),
]

SEPARATOR_CHOICES = (",", ";", "|", "\\n", "空格")

SOURCE_MODES = [
    ("api", "接口分页"),
    ("url_text", "URL 文本"),
]


class ApiBatchTab(BaseTab):
    """接口批量提取水印页签。"""

    title = "接口批量提取"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme, padding=0)
        scroll.pack(fill="both", expand=True)
        outer = ttk.Frame(scroll.inner, padding=20)
        outer.pack(fill="both", expand=True)

        ttk.Label(outer, text="从接口批量提取水印", style="Title.TLabel").pack(anchor="w")
        ttk.Label(
            outer,
            text="请求接口并自动遍历所有分页，从指定字段解析一个或多个图片 URL（按分隔符拆分），"
                 "并发下载图片并提取隐藏水印；完成后可筛选、复制与导出 JSON/CSV。",
            style="Subtitle.TLabel", wraplength=840, justify="left",
        ).pack(anchor="w", pady=(2, 10))

        # 变量初始化
        self.url_var = tk.StringVar()
        self.method_var = tk.StringVar(value="GET")
        self.start_page_var = tk.StringVar(value="1")
        self.page_size_var = tk.StringVar(value="20")
        self.max_pages_var = tk.StringVar(value="0")
        self.workers_var = tk.StringVar(value="4")
        self.page_param_var = tk.StringVar(value="page")
        self.page_size_param_var = tk.StringVar(value="page_size")
        self.timeout_var = tk.StringVar(value="15")
        self.max_images_var = tk.StringVar(value="0")
        self.total_pages_path_var = tk.StringVar()
        self.total_count_path_var = tk.StringVar()
        self.has_more_path_var = tk.StringVar()
        self.data_path_var = tk.StringVar()
        self.url_field_var = tk.StringVar()
        self.separator_var = tk.StringVar(value=",")
        self.download_with_headers_var = tk.BooleanVar(value=False)
        self.adv_var = tk.BooleanVar(value=False)
        self.only_failed = tk.BooleanVar(value=False)
        self.error_var = tk.StringVar(value="")
        self.stats_var = tk.StringVar(value="尚未开始")
        self.status_var = tk.StringVar(value="就绪")
        self.source_key_var = tk.StringVar(value="api")
        self.url_text_count_var = tk.StringVar(value="识别到 0 个 URL（去重后）")
        self._current_source = "api"
        self._url_total = 0
        self._fetch_done = False
        self._results: list[dict] = []
        self._item_records: dict[str, dict] = {}
        self._last_fetch: dict = {}
        self._last_summary: dict = {}
        self._preview_dir: Optional[str] = None
        self._last_export_path: Optional[str] = None

        # ------------------------------------------------------------ 数据来源
        self.source_box = ttk.Labelframe(outer, text="数据来源", padding=10)
        self.source_box.pack(fill="x")
        source_row = ttk.Frame(self.source_box)
        source_row.pack(fill="x")
        ttk.Label(source_row, text="来源方式", width=10).pack(side="left")
        self.source_api_radio = ttk.Radiobutton(
            source_row, text="接口分页（自动遍历分页与字段解析）",
            variable=self.source_key_var, value="api", command=self._toggle_source,
        )
        self.source_api_radio.pack(side="left", padx=(4, 16))
        self.source_url_radio = ttk.Radiobutton(
            source_row, text="URL 文本（直接粘贴图片链接）",
            variable=self.source_key_var, value="url_text", command=self._toggle_source,
        )
        self.source_url_radio.pack(side="left")

        # ------------------------------------------------------------ URL 文本
        self.url_text_box = ttk.Labelframe(outer, text="URL 文本", padding=10)
        ttk.Label(
            self.url_text_box,
            text="直接粘贴图片 URL（每行一个），也可粘贴包含链接的任意文本；自动识别 http/https 链接并按出现顺序去重，"
                 "完整保留 URL 内的括号（如 V1.0(1)、(UU18)）。",
            style="Subtitle.TLabel", wraplength=820, justify="left",
        ).pack(anchor="w")
        self.url_text = make_text(self.url_text_box, self.theme, height=7)
        self.url_text.configure(wrap="char")
        self.url_text.pack(fill="x", pady=(4, 0))
        self.url_text.bind("<KeyRelease>", lambda _event: self._update_url_count())
        url_tools = ttk.Frame(self.url_text_box)
        url_tools.pack(fill="x", pady=(6, 0))
        ttk.Button(url_tools, text="从剪贴板粘贴", style="Small.TButton",
                   command=self._paste_url_text).pack(side="left")
        ttk.Button(url_tools, text="清空", style="Small.TButton",
                   command=self._clear_url_text).pack(side="left", padx=(6, 0))
        ttk.Label(url_tools, textvariable=self.url_text_count_var,
                  style="Muted.TLabel").pack(side="left", padx=(10, 0))
        url_opts = ttk.Frame(self.url_text_box)
        url_opts.pack(fill="x", pady=(6, 0))
        ttk.Label(url_opts, text="并发").pack(side="left")
        ttk.Entry(url_opts, width=4, textvariable=self.workers_var).pack(side="left", padx=(4, 12))
        ttk.Label(url_opts, text="超时(秒)").pack(side="left")
        ttk.Entry(url_opts, width=5, textvariable=self.timeout_var).pack(side="left", padx=(4, 12))
        ttk.Label(url_opts, text="最大图片数").pack(side="left")
        ttk.Entry(url_opts, width=5, textvariable=self.max_images_var).pack(side="left", padx=(4, 12))
        ttk.Checkbutton(url_opts, text="下载图片时携带请求头（鉴权图片需要）",
                        variable=self.download_with_headers_var).pack(side="left")
        ttk.Label(
            self.url_text_box,
            text="自定义请求头与“接口分页”模式共用，可在其高级设置中填写；最大图片数填 0 表示不限制。",
            style="Muted.TLabel", wraplength=820, justify="left",
        ).pack(anchor="w", pady=(4, 0))

        # ------------------------------------------------------------ 接口配置
        self.api_box = ttk.Labelframe(outer, text="接口配置", padding=10)
        api_box = self.api_box
        api_box.pack(fill="x")

        url_row = ttk.Frame(api_box)
        url_row.pack(fill="x")
        ttk.Label(url_row, text="请求地址", width=10).pack(side="left")
        self.url_entry = ttk.Entry(url_row, textvariable=self.url_var)
        self.url_entry.pack(side="left", fill="x", expand=True, padx=(4, 0))
        ttk.Label(api_box, text="例如：https://api.example.com/list?page={page}&page_size={page_size}",
                  style="Muted.TLabel").pack(anchor="w", pady=(3, 0))

        opt = ttk.Frame(api_box)
        opt.pack(fill="x", pady=(8, 0))
        opt.columnconfigure(3, weight=1)
        ttk.Label(opt, text="请求方式").grid(row=0, column=0, sticky="w")
        self.method_box = ttk.Combobox(opt, state="readonly", width=6, values=("GET", "POST"),
                                       textvariable=self.method_var)
        self.method_box.grid(row=0, column=1, sticky="w", padx=(4, 12))
        ttk.Label(opt, text="分页方式").grid(row=0, column=2, sticky="w")
        self.pagination_var = tk.StringVar(value=PAGINATION_MODES[0][1])
        self.pagination_box = ttk.Combobox(
            opt, state="readonly", width=26, textvariable=self.pagination_var,
            values=[label for _, label in PAGINATION_MODES],
        )
        self.pagination_box.current(0)
        self.pagination_box.grid(row=0, column=3, sticky="ew", padx=(4, 12))
        ttk.Label(opt, text="起始页").grid(row=0, column=4, sticky="w")
        ttk.Entry(opt, width=5, textvariable=self.start_page_var).grid(row=0, column=5, sticky="w", padx=(4, 10))
        ttk.Label(opt, text="每页数量").grid(row=0, column=6, sticky="w")
        ttk.Entry(opt, width=5, textvariable=self.page_size_var).grid(row=0, column=7, sticky="w", padx=(4, 0))

        ttk.Label(opt, text="最大页数").grid(row=1, column=0, sticky="w", pady=(6, 0))
        ttk.Entry(opt, width=5, textvariable=self.max_pages_var).grid(row=1, column=1, sticky="w", padx=(4, 12), pady=(6, 0))
        ttk.Label(opt, text="并发").grid(row=1, column=2, sticky="w", pady=(6, 0))
        ttk.Entry(opt, width=4, textvariable=self.workers_var).grid(row=1, column=3, sticky="w", padx=(4, 12), pady=(6, 0))
        ttk.Label(opt, text="超时(秒)").grid(row=1, column=4, sticky="w", pady=(6, 0))
        ttk.Entry(opt, width=5, textvariable=self.timeout_var).grid(row=1, column=5, sticky="w", padx=(4, 10), pady=(6, 0))
        ttk.Label(opt, text="最大图片数").grid(row=1, column=6, sticky="w", pady=(6, 0))
        ttk.Entry(opt, width=5, textvariable=self.max_images_var).grid(row=1, column=7, sticky="w", padx=(4, 0), pady=(6, 0))

        ttk.Label(
            api_box,
            text="地址/请求体可用 {page}、{page_size}、{offset} 占位符；自动模式下有 {page}/{offset} 走占位符分页，"
                 "否则自动追加查询参数。最大页数填 0 表示一直请求到空页、重复页或总页数字段结束。",
            style="Muted.TLabel", wraplength=800, justify="left",
        ).pack(anchor="w", pady=(5, 0))

        ttk.Checkbutton(api_box, text="显示高级设置（请求头、POST 请求体、分页参数名、总页数字段、超时等）",
                        variable=self.adv_var, command=self._toggle_advanced).pack(anchor="w", pady=(4, 0))
        self.adv_frame = ttk.Frame(api_box)
        self._build_advanced(self.adv_frame)

        # ------------------------------------------------------------ 响应字段
        self.fields_box = ttk.Labelframe(outer, text="响应字段", padding=10)
        fields_box = self.fields_box
        fields_box.pack(fill="x", pady=(10, 0))
        fields_row = ttk.Frame(fields_box)
        fields_row.pack(fill="x")
        fields_row.columnconfigure(1, weight=1)
        fields_row.columnconfigure(3, weight=1)
        ttk.Label(fields_row, text="数据列表字段路径").grid(row=0, column=0, sticky="w")
        ttk.Entry(fields_row, width=12, textvariable=self.data_path_var).grid(
            row=0, column=1, sticky="ew", padx=(4, 12))
        ttk.Label(fields_row, text="图片 URL 字段").grid(row=0, column=2, sticky="w")
        ttk.Entry(fields_row, width=12, textvariable=self.url_field_var).grid(
            row=0, column=3, sticky="ew", padx=(4, 12))
        ttk.Label(fields_row, text="URL 分隔符").grid(row=0, column=4, sticky="w")
        self.separator_box = ttk.Combobox(fields_row, width=7, state="normal", textvariable=self.separator_var,
                                          values=SEPARATOR_CHOICES)
        self.separator_box.grid(row=0, column=5, sticky="w", padx=(4, 0))
        ttk.Label(
            fields_box,
            text="字段路径支持 data.list、data.list[0].url、data[\"url\"]；留空数据路径表示响应根节点。"
                 "字段值含多个图片 URL 时按分隔符拆分（支持 \\n、\\t、空格写法，留空表示整个字段值就是一个 URL）；"
                 "字段值是字符串数组时会自动展开。",
            style="Muted.TLabel", wraplength=800, justify="left",
        ).pack(anchor="w", pady=(5, 0))

        # ------------------------------------------------------------ 操作按钮
        action = ttk.Frame(outer)
        action.pack(fill="x", pady=(10, 0))
        self.run_btn = ttk.Button(action, text="开始请求并提取", style="Accent.TButton", command=self._run)
        self.run_btn.pack(side="left")
        self.preview_btn = ttk.Button(action, text="解析第一页预览", command=self._preview)
        self.preview_btn.pack(side="left", padx=(8, 0))
        self.cancel_btn = ttk.Button(action, text="取消", state="disabled", command=self._cancel)
        self.cancel_btn.pack(side="left", padx=(8, 0))
        ttk.Button(action, text="清空结果", command=self._clear_results).pack(side="left", padx=(8, 0))
        self.progress = ttk.Progressbar(action, mode="determinate", maximum=100, length=180)
        self.progress.pack(side="left", fill="x", expand=True, padx=(14, 0))
        ttk.Label(action, textvariable=self.status_var, style="Muted.TLabel").pack(side="left", padx=(10, 0))
        ttk.Label(outer, textvariable=self.error_var, style="Error.TLabel", wraplength=860,
                  justify="left").pack(anchor="w", pady=(4, 0))

        # ------------------------------------------------------------ 提取结果
        result_box = ttk.Labelframe(outer, text="提取结果", padding=10)
        result_box.pack(fill="both", expand=True, pady=(10, 0))
        bar = ttk.Frame(result_box)
        bar.pack(fill="x")
        ttk.Label(bar, textvariable=self.stats_var, style="Muted.TLabel").pack(side="left")
        ttk.Checkbutton(bar, text="只看失败/已取消", variable=self.only_failed,
                        command=self._refresh_results_view).pack(side="right")
        btns = ttk.Frame(result_box)
        btns.pack(fill="x", pady=(6, 6))
        self.export_json_btn = ttk.Button(btns, text="导出 JSON…", style="Small.TButton",
                                          command=lambda: self._export("json"), state="disabled")
        self.export_json_btn.pack(side="left")
        self.export_csv_btn = ttk.Button(btns, text="导出 CSV…", style="Small.TButton",
                                         command=lambda: self._export("csv"), state="disabled")
        self.export_csv_btn.pack(side="left", padx=(6, 0))
        ttk.Button(btns, text="复制全部水印文本", style="Small.TButton",
                   command=self._copy_all_texts).pack(side="left", padx=(6, 0))

        export_bar = ttk.Frame(result_box)
        export_bar.pack(fill="x", pady=(0, 6))
        ttk.Label(export_bar, text="导出文件：", style="Muted.TLabel").pack(side="left")
        self.export_path_var = tk.StringVar(value="尚未导出")
        self.export_path_label = ttk.Label(export_bar, textvariable=self.export_path_var,
                                           style="Muted.TLabel")
        self.export_path_label.pack(side="left", fill="x", expand=True, padx=(2, 8))
        self.open_export_btn = ttk.Button(export_bar, text="打开文件", style="Small.TButton",
                                          state="disabled", command=self._open_export_file)
        self.open_export_btn.pack(side="right")
        self.reveal_export_btn = ttk.Button(export_bar, text="打开所在目录", style="Small.TButton",
                                            state="disabled", command=self._reveal_export_file)
        self.reveal_export_btn.pack(side="right", padx=(0, 6))

        # 使用固定高度与固定详情宽度，避免选中不同记录时详情文本/字段行数变化
        # 导致结果区反复撑开、滚动条闪现、列表宽度抖动。
        split = ttk.Frame(result_box, height=690)
        split.pack(fill="both", expand=True)
        split.grid_propagate(False)
        split.columnconfigure(0, weight=1)
        split.columnconfigure(1, weight=0)
        split.rowconfigure(0, weight=1)
        tree_wrap = ttk.Frame(split)
        tree_wrap.grid(row=0, column=0, sticky="nsew")
        tree_wrap.rowconfigure(0, weight=1)
        tree_wrap.columnconfigure(0, weight=1)
        self.tree = ttk.Treeview(
            tree_wrap, columns=("index", "status", "text", "url", "elapsed"),
            show="headings", height=8, selectmode="browse",
        )
        self.tree.heading("index", text="序号")
        self.tree.heading("status", text="状态")
        self.tree.heading("text", text="水印信息 / 错误")
        self.tree.heading("url", text="图片 URL")
        self.tree.heading("elapsed", text="耗时")
        self.tree.column("index", width=40, minwidth=36, stretch=False, anchor="center")
        self.tree.column("status", width=56, minwidth=50, stretch=False, anchor="center")
        self.tree.column("text", width=170, minwidth=100, stretch=True)
        self.tree.column("url", width=210, minwidth=130, stretch=True)
        self.tree.column("elapsed", width=62, minwidth=56, stretch=False, anchor="e")
        vsb = ttk.Scrollbar(tree_wrap, orient="vertical", command=self.tree.yview)
        hsb = ttk.Scrollbar(tree_wrap, orient="horizontal", command=self.tree.xview)
        self.tree.configure(yscrollcommand=vsb.set, xscrollcommand=hsb.set)
        self.tree.grid(row=0, column=0, sticky="nsew")
        vsb.grid(row=0, column=1, sticky="ns")
        hsb.grid(row=1, column=0, sticky="ew")
        self.tree.bind("<<TreeviewSelect>>", self._on_select)
        self.tree.bind("<Double-1>", self._on_double_click)
        self.empty_label = tk.Label(tree_wrap, text="尚未执行接口请求\n\n填写接口地址与字段路径后点击“开始请求并提取”",
                                    justify="center", font=(self.theme.ui_font, 11))
        self.theme.register(self.empty_label, "surface")
        try:
            self.empty_label.configure(fg=self.theme.palette["muted"])
        except tk.TclError:
            pass
        self.empty_label.place(relx=0.5, rely=0.5, anchor="center")

        detail = ttk.Frame(split, width=380)
        detail.grid(row=0, column=1, sticky="nsew", padx=(10, 0))
        detail.pack_propagate(False)

        detail_bar = ttk.Frame(detail)
        detail_bar.pack(fill="x")
        ttk.Label(detail_bar, text="识别结果", style="Section.TLabel").pack(side="left")
        self.copy_url_btn = ttk.Button(detail_bar, text="复制 URL", style="Small.TButton",
                                       state="disabled", command=self._copy_selected_url)
        self.copy_url_btn.pack(side="right")
        self.copy_text_btn = ttk.Button(detail_bar, text="复制水印", style="Small.TButton",
                                        state="disabled", command=self._copy_selected_text)
        self.copy_text_btn.pack(side="right", padx=(0, 6))

        # 图片预览使用固定高度容器，切换记录时不会把下方结果区顶得上下抖动。
        preview_holder = ttk.Frame(detail, height=196)
        preview_holder.pack(fill="x", pady=(6, 6))
        preview_holder.pack_propagate(False)
        self.result_preview = ImagePreview(
            preview_holder, self.theme, max_size=(360, 148),
            empty_text="暂无图片预览\n\n选中记录后会在这里显示对应图片",
        )
        self.result_preview.pack(fill="both", expand=True)

        self.hint_var = tk.StringVar(value="")
        self.result_panel = ResultPanel(detail, self.theme, height=5, copy_text="复制完整结果",
                                        hint_var=self.hint_var)
        self.result_panel.pack(fill="both", expand=True)
        self.result_panel.set_hint("在左侧列表选择一条记录，可查看对应图片与完整水印文本、算法、置信度与错误详情。")
        self.result_text = self.result_panel.text

        self._load_config()
        self._toggle_advanced()
        self._toggle_source()
        self._update_url_count()
        self.primary_action = self._run

    def _build_advanced(self, parent) -> None:
        row1 = ttk.Frame(parent)
        row1.pack(fill="x", pady=(6, 0))
        ttk.Label(row1, text="请求头（每行 Key: Value）", width=20).pack(anchor="w")
        self.headers_text = make_text(parent, self.theme, height=3)
        self.headers_text.configure(wrap="none")
        self.headers_text.pack(fill="x", pady=(2, 0))
        ttk.Label(parent, text="例如：Authorization: Bearer <token>    X-Request-Id: demo",
                  style="Muted.TLabel").pack(anchor="w", pady=(2, 0))

        ttk.Label(parent, text="POST 请求体（JSON，可含 {page} / {page_size} / {offset}）",
                  style="Muted.TLabel").pack(anchor="w", pady=(6, 0))
        self.body_text = make_text(parent, self.theme, height=3)
        self.body_text.configure(wrap="none")
        self.body_text.pack(fill="x", pady=(2, 0))
        ttk.Label(parent, text='例如：{"page": {page}, "pageSize": {page_size}, "status": "done"}',
                  style="Muted.TLabel").pack(anchor="w", pady=(2, 0))

        row2 = ttk.Frame(parent)
        row2.pack(fill="x", pady=(8, 0))
        ttk.Label(row2, text="页码参数名").pack(side="left")
        ttk.Entry(row2, width=10, textvariable=self.page_param_var).pack(side="left", padx=(4, 12))
        ttk.Label(row2, text="每页数量参数名").pack(side="left")
        ttk.Entry(row2, width=11, textvariable=self.page_size_param_var).pack(side="left", padx=(4, 0))
        ttk.Label(row2, text="（仅查询参数分页时生效）", style="Muted.TLabel").pack(side="left", padx=(8, 0))

        row3 = ttk.Frame(parent)
        row3.pack(fill="x", pady=(6, 0))
        ttk.Label(row3, text="总页数字段路径").pack(side="left")
        ttk.Entry(row3, width=18, textvariable=self.total_pages_path_var).pack(side="left", padx=(4, 12))
        ttk.Label(row3, text="总记录数字段路径").pack(side="left")
        ttk.Entry(row3, width=18, textvariable=self.total_count_path_var).pack(side="left", padx=(4, 0))
        row4 = ttk.Frame(parent)
        row4.pack(fill="x", pady=(6, 0))
        ttk.Label(row4, text="是否还有下一页字段").pack(side="left")
        ttk.Entry(row4, width=22, textvariable=self.has_more_path_var).pack(side="left", padx=(4, 0))
        ttk.Label(parent, text="可选，例如 TotalAccount、data.totalPages、data.hasMore；配置后按接口返回值判断是否继续翻页，"
                              "不配置则默认翻到空页/重复页为止。",
                  style="Muted.TLabel", wraplength=780, justify="left").pack(anchor="w", pady=(2, 0))
        ttk.Checkbutton(parent, text="下载图片时携带请求头（鉴权图片需要）",
                        variable=self.download_with_headers_var).pack(anchor="w", pady=(4, 0))

    # ------------------------------------------------------------------ 数据来源
    def _source_key(self) -> str:
        """返回当前数据来源：``api`` 或 ``url_text``。"""
        return "url_text" if self.source_key_var.get() == "url_text" else "api"

    def _toggle_source(self) -> None:
        """按数据来源显示接口配置或 URL 文本输入区，保持操作按钮顺序稳定。"""
        if self._source_key() == "url_text":
            self.api_box.pack_forget()
            self.fields_box.pack_forget()
            if not self.url_text_box.winfo_manager():
                self.url_text_box.pack(fill="x", after=self.source_box)
            try:
                self.preview_btn.pack_forget()
                self.run_btn.configure(text="开始提取")
            except (tk.TclError, AttributeError):
                pass
        else:
            if self.url_text_box.winfo_manager():
                self.url_text_box.pack_forget()
            if not self.api_box.winfo_manager():
                self.api_box.pack(fill="x", after=self.source_box)
            if not self.fields_box.winfo_manager():
                self.fields_box.pack(fill="x", pady=(10, 0), after=self.api_box)
            try:
                if not self.preview_btn.winfo_manager():
                    self.preview_btn.pack(side="left", padx=(8, 0), after=self.run_btn)
                self.run_btn.configure(text="开始请求并提取")
            except (tk.TclError, AttributeError):
                pass
        self._update_empty_state()
        self._update_stats()

    def _update_url_count(self) -> None:
        """刷新 URL 文本中识别到的去重链接数量。"""
        try:
            count = len(api_batch.parse_url_text(self._read_text(self.url_text)))
            self.url_text_count_var.set(f"识别到 {count} 个 URL（去重后）")
        except (tk.TclError, AttributeError):
            pass

    def _paste_url_text(self) -> None:
        """把剪贴板文本追加到 URL 文本框中。"""
        try:
            text = self.clipboard_get()
        except tk.TclError:
            self.toast("剪贴板中没有可粘贴的文本", kind="warning")
            return
        if not text.strip():
            self.toast("剪贴板文本为空", kind="warning")
            return
        current = self._read_text(self.url_text)
        if current and not current.endswith("\n"):
            self.url_text.insert("end", "\n")
        self.url_text.insert("end", text.strip() + "\n")
        self._update_url_count()

    def _clear_url_text(self) -> None:
        """清空 URL 文本框与错误提示。"""
        self.url_text.delete("1.0", "end")
        self.error_var.set("")
        self._update_url_count()

    # ------------------------------------------------------------------ 配置读写
    def _toggle_advanced(self) -> None:
        if self.adv_var.get():
            self.adv_frame.pack(fill="x", pady=(4, 0))
        else:
            self.adv_frame.pack_forget()

    @staticmethod
    def _read_text(widget: tk.Text) -> str:
        return widget.get("1.0", "end-1c")

    def _load_config(self) -> None:
        section = {}
        if self.config is not None:
            value = self.config.get("api", {})
            if isinstance(value, dict):
                section = value
        if not section:
            self.body_text.insert("1.0", "{}")
            return
        self.url_var.set(str(section.get("url", "")))
        method = str(section.get("method", "GET")).upper()
        if method not in ("GET", "POST"):
            method = "GET"
        self.method_var.set(method)
        mode = str(section.get("pagination_mode", "auto"))
        for index, (key, _label) in enumerate(PAGINATION_MODES):
            if key == mode:
                self.pagination_box.current(index)
                self.pagination_var.set(PAGINATION_MODES[index][1])
                break
        self.start_page_var.set(str(section.get("start_page", "1")))
        self.page_size_var.set(str(section.get("page_size", "20")))
        self.max_pages_var.set(str(section.get("max_pages", "0")))
        self.workers_var.set(str(section.get("workers", "4")))
        self.page_param_var.set(str(section.get("page_param", "page")))
        self.page_size_param_var.set(str(section.get("page_size_param", "page_size")))
        self.timeout_var.set(str(section.get("timeout", "15")))
        self.max_images_var.set(str(section.get("max_images", "0")))
        self.total_pages_path_var.set(str(section.get("total_pages_path", "")))
        self.total_count_path_var.set(str(section.get("total_count_path", "")))
        self.has_more_path_var.set(str(section.get("has_more_path", "")))
        self.data_path_var.set(str(section.get("data_path", "")))
        self.url_field_var.set(str(section.get("url_field", "")))
        self.separator_var.set(str(section.get("separator", ",")))
        source_mode = str(section.get("source_mode", "api"))
        if source_mode not in ("api", "url_text"):
            source_mode = "api"
        self.source_key_var.set(source_mode)
        url_text = str(section.get("url_text", ""))
        if url_text:
            self.url_text.insert("1.0", url_text)
        self.download_with_headers_var.set(bool(section.get("download_with_headers", False)))
        headers = str(section.get("headers", ""))
        if headers:
            self.headers_text.insert("1.0", headers)
        body = str(section.get("body_template", "{}"))
        if body:
            self.body_text.insert("1.0", body)
        # 如果已有高级配置则自动展开，避免隐藏用户之前的设置
        if headers or section.get("body_template", "{}") not in ("", "{}") \
                or section.get("total_pages_path") or section.get("total_count_path") \
                or section.get("has_more_path") or section.get("download_with_headers"):
            self.adv_var.set(True)

    def _save_config(self) -> None:
        if self.config is None:
            return
        try:
            data = {
                "url": self.url_var.get().strip(),
                "method": self.method_var.get().strip().upper(),
                "pagination_mode": self._pagination_mode(),
                "start_page": self.start_page_var.get().strip(),
                "page_size": self.page_size_var.get().strip(),
                "max_pages": self.max_pages_var.get().strip(),
                "workers": self.workers_var.get().strip(),
                "page_param": self.page_param_var.get().strip(),
                "page_size_param": self.page_size_param_var.get().strip(),
                "timeout": self.timeout_var.get().strip(),
                "max_images": self.max_images_var.get().strip(),
                "total_pages_path": self.total_pages_path_var.get().strip(),
                "total_count_path": self.total_count_path_var.get().strip(),
                "has_more_path": self.has_more_path_var.get().strip(),
                "data_path": self.data_path_var.get().strip(),
                "url_field": self.url_field_var.get().strip(),
                "separator": self.separator_var.get(),
                "source_mode": self._source_key(),
                "url_text": self._read_text(self.url_text),
                "download_with_headers": bool(self.download_with_headers_var.get()),
                "headers": self._read_text(self.headers_text),
                "body_template": self._read_text(self.body_text),
            }
            self.config.update_section("api", **data)
            self.config.save()
        except Exception as exc:  # noqa: BLE001
            self.log(f"保存接口配置失败：{exc}")

    def _pagination_mode(self) -> str:
        index = self.pagination_box.current()
        if 0 <= index < len(PAGINATION_MODES):
            return PAGINATION_MODES[index][0]
        return "auto"

    def _collect_config(self) -> ApiBatchConfig:
        method = self.method_var.get().strip().upper()
        if method not in ("GET", "POST"):
            method = "GET"
        cfg = ApiBatchConfig(
            url_template=self.url_var.get().strip(),
            method=method,
            headers=self._read_text(self.headers_text),
            body_template=self._read_text(self.body_text),
            pagination_mode=self._pagination_mode(),
            start_page=parse_int(self.start_page_var.get(), "起始页码"),
            page_size=parse_int(self.page_size_var.get(), "每页数量"),
            max_pages=parse_int(self.max_pages_var.get(), "最大页数"),
            page_param=self.page_param_var.get().strip() or "page",
            page_size_param=self.page_size_param_var.get().strip(),
            total_pages_path=self.total_pages_path_var.get().strip(),
            total_count_path=self.total_count_path_var.get().strip(),
            has_more_path=self.has_more_path_var.get().strip(),
            data_path=self.data_path_var.get().strip(),
            url_field=self.url_field_var.get().strip(),
            separator=self.separator_var.get(),
            timeout=parse_float(self.timeout_var.get(), "超时时间"),
            workers=parse_int(self.workers_var.get(), "并发数"),
            max_images=parse_int(self.max_images_var.get(), "最大图片数量"),
            download_with_headers=bool(self.download_with_headers_var.get()),
        )
        return cfg.normalized()

    def _prepare_config(self) -> ApiBatchConfig | None:
        self.error_var.set("")
        try:
            return self._collect_config()
        except ApiBatchError as exc:
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return None
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return None

    # ------------------------------------------------------------------ 执行任务
    def focus_primary_path(self) -> bool:
        try:
            if self._source_key() == "url_text":
                self.url_text.focus_set()
                return True
            self.url_entry.focus_set()
            self.url_entry.selection_range(0, "end")
            return True
        except tk.TclError:
            return False

    def _set_running(self, running: bool) -> None:
        state = "disabled" if running else "normal"
        for btn in (self.run_btn, self.preview_btn):
            try:
                btn.configure(state=state)
            except tk.TclError:
                pass
        for radio in (getattr(self, "source_api_radio", None), getattr(self, "source_url_radio", None)):
            if radio is None:
                continue
            try:
                radio.configure(state=state)
            except tk.TclError:
                pass
        try:
            self.cancel_btn.configure(state="normal" if running else "disabled")
        except tk.TclError:
            pass

    def _cancel(self) -> None:
        self.status_var.set("正在取消…")
        try:
            self.cancel_btn.configure(state="disabled")
        except tk.TclError:
            pass
        self.app.cancel_current()

    # ------------------------------------------------------------------ 预览缓存与面板状态
    def _cleanup_preview_dir(self) -> None:
        if self._preview_dir:
            shutil.rmtree(self._preview_dir, ignore_errors=True)
            self._preview_dir = None

    def _reset_preview_dir(self) -> None:
        self._cleanup_preview_dir()
        try:
            self._preview_dir = tempfile.mkdtemp(prefix="qcore_api_preview_")
        except Exception:  # noqa: BLE001
            self._preview_dir = None

    def on_close(self) -> None:
        """关闭窗口时清理本次任务的图片预览缓存。"""
        self._cleanup_preview_dir()

    def _reset_export_state(self) -> None:
        self._last_export_path = None
        try:
            self.export_path_var.set("尚未导出")
            self.open_export_btn.configure(state="disabled")
            self.reveal_export_btn.configure(state="disabled")
        except (tk.TclError, AttributeError):
            pass

    def _clear_preview(self, message: str = "") -> None:
        try:
            self.result_preview.clear()
            self.result_preview.info_var.set(message)
        except (tk.TclError, AttributeError):
            pass

    def _set_copy_buttons(self, record: Optional[dict]) -> None:
        try:
            can_text = bool(record and record.get("status") == "成功" and record.get("text"))
            can_url = bool(record and record.get("url"))
            self.copy_text_btn.configure(state="normal" if can_text else "disabled")
            self.copy_url_btn.configure(state="normal" if can_url else "disabled")
        except (tk.TclError, AttributeError):
            pass

    def _begin_run_ui(self, *, busy_text: str, result_text: str) -> str:
        """重置上次结果并切换到运行中状态，返回本次预览缓存目录。"""
        self._reset_preview_dir()
        preview_dir = self._preview_dir
        self._results = []
        self._item_records = {}
        self._url_total = 0
        self._fetch_done = False
        self._last_fetch = {}
        self._last_summary = {}
        self.tree.delete(*self.tree.get_children())
        self._update_empty_state()
        self._refresh_action_buttons()
        self._reset_export_state()
        self._set_copy_buttons(None)
        self._clear_preview()
        self.stats_var.set(busy_text)
        self.progress["value"] = 0
        self.status_var.set(busy_text)
        self.result_panel.set_status("busy", "提取中")
        self.result_panel.set_note("")
        self.result_panel.set_result(result_text)
        self.result_panel.set_details([])
        self.result_panel.set_hint("任务在后台线程执行，可点击“取消”停止；完成后选中记录可查看对应图片。")
        return preview_dir or ""

    def _run(self) -> None:
        if self._source_key() == "url_text":
            self._run_url_text()
            return
        cfg = self._prepare_config()
        if cfg is None:
            return
        self._save_config()
        self._current_source = "api"
        preview_dir = self._begin_run_ui(
            busy_text="正在请求接口分页…",
            result_text="正在请求接口并解析图片 URL…",
        )

        cancel_event = self.app.cancel_event

        def worker():
            def on_fetch(info):
                self.app.post(lambda: self._on_fetch(info))

            def on_record(record):
                self.app.post(lambda rec=record: self._append_result(rec))

            return api_batch.run_api_batch(
                cfg,
                log=self.app.post_log,
                progress=self.app.post_progress,
                cancel_event=cancel_event,
                on_record=on_record,
                on_fetch=on_fetch,
                preview_dir=preview_dir,
            )

        self._set_running(True)
        ok = self.run_task("接口批量提取", worker, on_success=self._on_done,
                           on_error=self._on_error, cancelable=True)
        if not ok:
            self._set_running(False)

    def _run_url_text(self) -> None:
        """直接从 URL 文本框解析链接并下载图片提取水印。"""
        self.error_var.set("")
        try:
            workers = parse_int(self.workers_var.get(), "并发数")
            timeout = parse_float(self.timeout_var.get(), "超时时间")
            max_images = parse_int(self.max_images_var.get(), "最大图片数量")
        except ApiBatchError as exc:
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return
        if workers < 1 or workers > 16:
            message = "参数错误：并发数需为 1 到 16 之间的整数"
            self.error_var.set(message)
            self.toast(message, kind="error")
            return
        if timeout <= 0:
            message = "参数错误：超时时间需大于 0"
            self.error_var.set(message)
            self.toast(message, kind="error")
            return
        if max_images < 0:
            message = "参数错误：最大图片数量不能为负数"
            self.error_var.set(message)
            self.toast(message, kind="error")
            return
        urls = api_batch.parse_url_text(self._read_text(self.url_text))
        self._update_url_count()
        if not urls:
            message = "未识别到有效的图片 URL（需以 http:// 或 https:// 开头）"
            self.error_var.set(message)
            self.toast(message, kind="error")
            return
        self._save_config()
        self._current_source = "url_text"
        preview_dir = self._begin_run_ui(
            busy_text="正在下载 URL 图片并提取…",
            result_text=f"已识别 {len(urls)} 个图片 URL，正在下载并提取水印…",
        )
        cancel_event = self.app.cancel_event
        download_with_headers = bool(self.download_with_headers_var.get())
        headers_text = self._read_text(self.headers_text) if download_with_headers else ""

        def worker():
            def on_fetch(info):
                self.app.post(lambda: self._on_fetch(info))

            def on_record(record):
                self.app.post(lambda rec=record: self._append_result(rec))

            return api_batch.run_url_batch(
                urls,
                workers=workers,
                timeout=timeout,
                headers=headers_text,
                download_with_headers=download_with_headers,
                max_images=max_images,
                log=self.app.post_log,
                progress=self.app.post_progress,
                cancel_event=cancel_event,
                on_record=on_record,
                on_fetch=on_fetch,
                preview_dir=preview_dir,
            )

        self._set_running(True)
        ok = self.run_task("URL 文本提取", worker, on_success=self._on_done,
                           on_error=self._on_error, cancelable=True)
        if not ok:
            self._set_running(False)

    def _preview(self) -> None:
        cfg = self._prepare_config()
        if cfg is None:
            return
        self._save_config()
        self.progress["value"] = 0
        self.status_var.set("正在请求起始页…")
        self.result_panel.set_status("busy", "解析中")
        self.result_panel.set_result("正在请求接口起始页并解析图片 URL…")
        self.result_panel.set_details([])
        self.result_panel.set_hint("预览只请求起始页，不会下载图片。")
        cancel_event = self.app.cancel_event

        def worker():
            return api_batch.preview_first_page(
                cfg, log=self.app.post_log, cancel_event=cancel_event,
            )

        self._set_running(True)
        ok = self.run_task("解析接口第一页", worker, on_success=self._on_preview_done,
                           on_error=self._on_preview_error, cancelable=True)
        if not ok:
            self._set_running(False)

    def _on_fetch(self, info: dict) -> None:
        self._fetch_done = True
        self._url_total = int(info.get("url_count", 0) or 0)
        is_url_text = self._current_source == "url_text" or info.get("source") == "url_text"
        self._update_stats()
        if is_url_text:
            self.status_var.set(f"已解析 {self._url_total} 个 URL，开始下载并提取…")
            self.result_panel.set_result(f"已解析 {self._url_total} 个图片 URL，正在下载并提取水印…")
            return
        pages = info.get("pages_fetched", info.get("pages", 0))
        self.status_var.set(f"已获取 {self._url_total} 个 URL（共 {pages} 页），开始下载并提取…")
        self.result_panel.set_result(f"已获取 {self._url_total} 个图片 URL，正在下载并提取水印…")
        if info.get("warnings"):
            for warning in info["warnings"]:
                self.log(f"分页提示：{warning}")

    def _append_result(self, record: dict) -> None:
        self._results.append(record)
        if self._record_passes_filter(record):
            self._insert_record(record)
            children = self.tree.get_children()
            if children:
                self.tree.see(children[-1])
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()

    def _record_values(self, record: dict) -> tuple:
        status = str(record.get("status", ""))
        detail = record.get("text") if status == "成功" else record.get("error", "")
        return (
            record.get("index", ""),
            status,
            str(detail or ""),
            record.get("url", ""),
            f"{record.get('elapsed_ms', 0)} ms",
        )

    def _insert_record(self, record: dict) -> None:
        item = self.tree.insert("", "end", values=self._record_values(record))
        self._item_records[item] = record

    def _record_passes_filter(self, record: dict) -> bool:
        if self.only_failed.get() and record.get("status") == "成功":
            return False
        return True

    def _refresh_results_view(self) -> None:
        self.tree.delete(*self.tree.get_children())
        self._item_records = {}
        for record in self._results:
            if self._record_passes_filter(record):
                self._insert_record(record)
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()

    def _update_empty_state(self) -> None:
        if self.tree.get_children():
            self.empty_label.place_forget()
        elif not self._results:
            if self._source_key() == "url_text":
                self.empty_label.configure(text="尚未执行 URL 提取\n\n粘贴图片 URL 文本后点击“开始提取”")
            else:
                self.empty_label.configure(text="尚未执行接口请求\n\n填写接口地址与字段路径后点击“开始请求并提取”")
            self.empty_label.place(relx=0.5, rely=0.5, anchor="center")
        else:
            self.empty_label.configure(text="当前筛选条件下没有记录")
            self.empty_label.place(relx=0.5, rely=0.5, anchor="center")

    def _update_stats(self) -> None:
        is_url_text = self._current_source == "url_text"
        if not self._fetch_done and not self._results:
            if self.app.busy:
                self.stats_var.set("正在下载并提取…" if is_url_text else "正在请求接口分页…")
            else:
                self.stats_var.set("尚未开始")
            return
        success = sum(1 for r in self._results if r.get("status") == "成功")
        failed = sum(1 for r in self._results if r.get("status") == "失败")
        cancelled = sum(1 for r in self._results if r.get("status") == "已取消")
        prefix = "URL 文本" if is_url_text else "接口 URL"
        text = f"{prefix} {self._url_total} · 已处理 {len(self._results)} · 成功 {success} · 失败 {failed}"
        if cancelled:
            text += f" · 已取消 {cancelled}"
        self.stats_var.set(text)

    def _refresh_action_buttons(self) -> None:
        state = "normal" if self._results else "disabled"
        try:
            self.export_json_btn.configure(state=state)
            self.export_csv_btn.configure(state=state)
        except (tk.TclError, AttributeError):
            pass

    # ------------------------------------------------------------------ 结果回调
    def _on_preview_done(self, preview: dict) -> None:
        self._set_running(False)
        urls = list(preview.get("urls") or [])
        page = preview.get("page", 1)
        item_count = int(preview.get("item_count", 0))
        raw_count = int(preview.get("raw_url_count", len(urls)))
        self.progress["value"] = 100
        self.status_var.set(f"预览完成：第 {page} 页数据项 {item_count} 个，图片 URL {len(urls)} 个")
        preview_lines = [f"{idx}. {url}" for idx, url in enumerate(urls[:100], start=1)]
        if len(urls) > 100:
            preview_lines.append(f"… 还有 {len(urls) - 100} 个 URL 未显示")
        if urls:
            self.result_panel.set_status("success", "预览成功")
            self.result_panel.set_result("\n".join(preview_lines))
            self.result_panel.set_hint("确认 URL 与字段配置无误后，点击“开始请求并提取”下载图片并提取水印。")
        else:
            self.result_panel.set_status("warning", "未提取到 URL")
            self.result_panel.set_result("第 %s 页未提取到任何图片 URL" % page)
            self.result_panel.set_hint("请检查数据列表字段路径、图片 URL 字段、URL 分隔符以及接口返回结构。")
        self.result_panel.set_note(f"第 {page} 页 · 数据项 {item_count} · URL {len(urls)}（原始 {raw_count}）")
        self.result_panel.set_details([
            ("页码", str(page)),
            ("数据项数量", str(item_count)),
            ("提取 URL 数量", f"{len(urls)}（去重后，原始 {raw_count}）"),
        ])
        self.toast(f"第一页解析完成：提取到 {len(urls)} 个图片 URL",
                   kind="success" if urls else "warning")

    def _on_preview_error(self, exc: Exception, tb: str) -> None:
        self._set_running(False)
        self.status_var.set(f"预览失败：{exc}")
        self.progress["value"] = 0
        self.result_panel.set_status("error", "预览失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(str(exc))
        self.result_panel.set_details([])
        self.result_panel.set_hint("请检查接口地址、请求头、字段路径与网络连接；可展开高级设置确认请求体与分页参数。")
        self.log(f"接口第一页预览失败：{exc}\n{tb}")
        self.toast(f"预览失败：{exc}", kind="error")

    def _on_done(self, data: dict) -> None:
        self._set_running(False)
        self.progress["value"] = 100
        self._fetch_done = True
        self._results = sorted(list(data.get("results") or []), key=lambda r: int(r.get("index", 0)))
        self._url_total = len(data.get("urls") or [])
        self._last_fetch = dict(data.get("fetch") or {})
        self._last_summary = dict(data.get("summary") or {})
        self._refresh_results_view()

        summary = self._last_summary
        fetch = self._last_fetch
        is_url_text = self._current_source == "url_text" or fetch.get("source") == "url_text"
        source_label = "URL 文本提取" if is_url_text else "接口批量提取"
        pages = int(fetch.get("pages_fetched", summary.get("pages", 0)) or 0)
        stop_reason = fetch.get("stop_reason", "")
        cancelled = bool(data.get("cancelled"))
        elapsed_ms = int(data.get("elapsed_ms", 0) or 0)
        success = int(summary.get("success", 0) or 0)
        failed = int(summary.get("failed", 0) or 0)
        cancelled_count = int(summary.get("cancelled", 0) or 0)

        stop_labels = {
            "single": "不分页（仅请求一页）",
            "empty": "空数据页",
            "repeated": "重复页（URL 均已出现）",
            "total_pages": "达到总页数",
            "total_count": "达到总记录数",
            "has_more": "接口返回无更多下一页",
            "max_pages": "达到最大页数限制",
            "max_images": "达到最大图片数量限制",
            "http_end": "接口返回分页结束状态",
            "cancelled": "任务已取消",
        }
        if is_url_text:
            details = [
                ("数据来源", "URL 文本"),
                ("图片 URL 数量", str(self._url_total)),
                ("处理结果", f"成功 {success} / 失败 {failed}" + (f" / 已取消 {cancelled_count}" if cancelled_count else "")),
                ("总耗时", f"{elapsed_ms} ms"),
            ]
        else:
            details = [
                ("接口页数", str(pages)),
                ("图片 URL 数量", str(self._url_total)),
                ("处理结果", f"成功 {success} / 失败 {failed}" + (f" / 已取消 {cancelled_count}" if cancelled_count else "")),
                ("停止原因", stop_labels.get(stop_reason, stop_reason or "—")),
                ("总耗时", f"{elapsed_ms} ms"),
            ]
            warnings = fetch.get("warnings") or []
            if warnings:
                details.append(("分页提示", "；".join(str(w) for w in warnings)))
            if fetch.get("truncated"):
                details.append(("注意", "结果可能被页数/图片数量限制截断"))

        if not self._url_total:
            self.status_var.set("未提取到图片 URL")
            self.result_panel.set_status("warning", "未提取到 URL")
            if is_url_text:
                self.result_panel.set_note("URL 文本")
                self.result_panel.set_result("URL 文本中未识别到任何图片 URL")
                self.result_panel.set_details(details)
                self.result_panel.set_hint("请粘贴以 http:// 或 https:// 开头的图片链接，每个链接一行或直接用包含链接的文本粘贴。")
                self.toast("未识别到任何图片 URL，请检查 URL 文本", kind="warning", duration=3600)
                self.log("URL 文本提取结束：未识别到图片 URL")
            else:
                self.result_panel.set_note(f"共请求 {pages} 页")
                self.result_panel.set_result("接口响应中未提取到任何图片 URL")
                self.result_panel.set_details(details)
                self.result_panel.set_hint("请检查数据列表字段路径、图片 URL 字段与 URL 分隔符；可先用“解析第一页预览”验证字段配置。")
                self.toast("未提取到任何图片 URL，请检查字段路径与分隔符", kind="warning", duration=3600)
                self.log(f"接口批量提取结束：未提取到图片 URL（共请求 {pages} 页）")
            return

        if cancelled:
            self.status_var.set(f"已取消：已处理 {len(self._results)}/{self._url_total}")
            self.result_panel.set_status("warning", "任务已取消")
            self.result_panel.set_note(f"已处理 {len(self._results)}/{self._url_total}")
            self.result_panel.set_result(f"任务已取消：已处理 {len(self._results)}/{self._url_total} 张图片")
            self.result_panel.set_details(details)
            self.result_panel.set_hint("已保留取消前完成的结果，可导出 JSON/CSV。")
            self.toast(f"{source_label}已取消：已处理 {len(self._results)}/{self._url_total}", kind="warning")
            self.log(f"{source_label}已取消：已处理 {len(self._results)}/{self._url_total}")
            return

        self.status_var.set(f"完成：成功 {success} / 失败 {failed}")
        kind = "success" if failed == 0 else "warning"
        title = "全部提取成功" if failed == 0 else "提取完成，部分失败"
        self.result_panel.set_status(kind, title)
        self.result_panel.set_note(f"成功 {success} / 失败 {failed} · {elapsed_ms} ms")
        if is_url_text:
            first_line = f"共解析 {self._url_total} 个图片 URL（来自 URL 文本）"
        else:
            first_line = f"共获取 {self._url_total} 个图片 URL（请求 {pages} 页）"
        summary_lines = [
            first_line,
            f"提取成功 {success} 个，失败 {failed} 个" + (f"，已取消 {cancelled_count} 个" if cancelled_count else ""),
            f"总耗时 {elapsed_ms} ms",
        ]
        if self._results:
            self.result_panel.set_result("\n".join(summary_lines))
            self.result_panel.set_details(details)
            self.result_panel.set_hint("在左侧列表选择记录查看完整水印文本、算法、置信度与错误详情；可复制或导出。")
            children = self.tree.get_children()
            if children:
                self.tree.selection_set(children[0])
                self.tree.focus(children[0])
                self._on_select()
            else:
                self.result_panel.set_hint("当前筛选条件下没有记录，可取消勾选“只看失败/已取消”查看全部结果。")
        else:
            self.result_panel.set_result("\n".join(summary_lines))
            self.result_panel.set_details(details)
        self.toast(f"{source_label}完成：成功 {success} / 失败 {failed}", kind=kind, duration=3600)
        self.log(f"{source_label}完成：URL {self._url_total}，成功 {success}，失败 {failed}，耗时 {elapsed_ms} ms")

    def _on_error(self, exc: Exception, tb: str) -> None:
        self._set_running(False)
        self._fetch_done = True
        self.status_var.set(f"任务失败：{exc}")
        self.progress["value"] = 0
        self._update_stats()
        self.result_panel.set_status("error", "任务失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(str(exc))
        self.result_panel.set_details([])
        if self._current_source == "url_text":
            self.result_panel.set_hint("请检查 URL 是否可访问、网络连接是否正常；可调整并发与超时后重试，或确认请求头是否必需。")
            self.log(f"URL 文本提取失败：{exc}\n{tb}")
            self.toast(f"URL 文本提取失败：{exc}", kind="error")
        else:
            self.result_panel.set_hint("请检查接口地址、请求头、字段路径与网络连接；可先用“解析第一页预览”排查。")
            self.log(f"接口批量提取失败：{exc}\n{tb}")
            self.toast(f"接口批量提取失败：{exc}", kind="error")

    def _clear_results(self) -> None:
        if self.app.busy:
            self.toast("任务正在运行，请等待完成或先取消", kind="warning")
            return
        self._cleanup_preview_dir()
        self._results = []
        self._item_records = {}
        self._url_total = 0
        self._fetch_done = False
        self._last_fetch = {}
        self._last_summary = {}
        self.tree.delete(*self.tree.get_children())
        self._set_copy_buttons(None)
        self._clear_preview()
        self._reset_export_state()
        self.result_panel.set_status("idle")
        self.result_panel.set_note("")
        self.result_panel.set_result("")
        self.result_panel.set_details([])
        self.result_panel.set_hint("在左侧列表选择一条记录，可查看对应图片与完整水印文本、算法、置信度与错误详情。")
        self.progress["value"] = 0
        self.status_var.set("就绪")
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()

    # ------------------------------------------------------------------ 选中与复制
    def _selected_record(self) -> Optional[dict]:
        item = self.tree.focus()
        if not item:
            selection = self.tree.selection()
            item = selection[0] if selection else ""
        return self._item_records.get(item)

    def _update_record_preview(self, record: dict) -> None:
        path_text = str(record.get("preview_path") or "")
        path = Path(path_text) if path_text else None
        if path is not None and path.is_file():
            self.result_preview.set_image(path)
            parts = [f"原图 {record.get('width', 0)} × {record.get('height', 0)} 像素"]
            if record.get("size_bytes"):
                parts.append(format_bytes(int(record.get("size_bytes", 0) or 0)))
            if record.get("status") == "成功":
                parts.append("水印已识别")
            self.result_preview.info_var.set(" · ".join(parts))
        else:
            if record.get("status") == "失败" and not record.get("width"):
                message = "图片未下载成功，暂无预览"
            else:
                message = "该记录暂无本地图片预览"
            self._clear_preview(message)

    def _on_select(self, _event=None) -> None:
        record = self._selected_record()
        if not record:
            return
        self._update_record_preview(record)
        self._set_copy_buttons(record)
        status = str(record.get("status", ""))
        if status == "成功":
            details = []
            self.result_panel.set_status("success", "提取成功")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("text", "")))
            algorithm = record.get("algorithm")
            algorithm_name = record.get("algorithm_name", "")
            details.extend([
                ("算法", f"{algorithm_name} (algorithm={algorithm})" if algorithm is not None else algorithm_name),
                ("置信度", f"{float(record.get('confidence', 0.0)):.4f}"),
                ("扩展帧", "是" if record.get("extended") else "否"),
                ("尺寸", f"{record.get('width', 0)}×{record.get('height', 0)}"),
                ("下载大小", format_bytes(int(record.get("size_bytes", 0) or 0))),
                ("耗时", f"{record.get('elapsed_ms', 0)} ms"),
            ])
            self.result_panel.set_hint("可点击“复制水印”只复制识别文本，或点击“复制完整结果”；顶部“复制 URL”可复制图片地址。")
        elif status == "已取消":
            self.result_panel.set_status("warning", "已取消")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("error", "任务已取消")))
            details = [("图片 URL", str(record.get("url", ""))),
                       ("耗时", f"{record.get('elapsed_ms', 0)} ms")]
            self.result_panel.set_hint("该图片未完成处理，可重新运行任务。")
        else:
            self.result_panel.set_status("error", "提取失败")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("error", "未知错误")))
            details = [("图片 URL", str(record.get("url", "")))]
            if record.get("width"):
                details.append(("尺寸", f"{record.get('width', 0)}×{record.get('height', 0)}"))
            if record.get("size_bytes"):
                details.append(("下载大小", format_bytes(int(record.get("size_bytes", 0) or 0))))
            details.append(("耗时", f"{record.get('elapsed_ms', 0)} ms"))
            self.result_panel.set_hint("请检查图片是否可访问、是否包含 QcoreScanKit 水印，或稍后重试。")
        self.result_panel.set_details(details)

    def _copy_selected_text(self) -> None:
        record = self._selected_record()
        if not record:
            self.toast("请先选择一条提取结果", kind="warning")
            return
        if record.get("status") != "成功":
            self.toast("当前记录没有成功识别的水印文本", kind="warning")
            return
        text = str(record.get("text", "") or "")
        if not text:
            self.toast("当前记录水印文本为空", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast(f"已复制水印文本（{len(text)} 字）", kind="success")

    def _copy_selected_url(self) -> None:
        record = self._selected_record()
        if not record or not record.get("url"):
            self.toast("请先选择一条带图片 URL 的记录", kind="warning")
            return
        url = str(record.get("url", ""))
        copy_to_clipboard(self, url)
        self.toast("已复制图片 URL", kind="success")

    def _on_double_click(self, _event=None) -> None:
        record = self._item_records.get(self.tree.focus())
        if not record:
            return
        value = record.get("text") if record.get("status") == "成功" else record.get("url", "")
        if value:
            copy_to_clipboard(self, str(value))
            self.toast("已复制", kind="success")

    def _copy_all_texts(self) -> None:
        lines = []
        for record in self._results:
            if record.get("status") == "成功":
                lines.append(f"{record.get('index', '')}\t{record.get('url', '')}\t{record.get('text', '')}")
        if not lines:
            self.toast("暂无成功提取的水印文本可复制", kind="warning")
            return
        copy_to_clipboard(self, "\n".join(lines))
        self.toast(f"已复制 {len(lines)} 条水印文本", kind="success")

    # ------------------------------------------------------------------ 导出
    def _export(self, fmt: str) -> None:
        if not self._results:
            self.toast("暂无提取结果可导出", kind="warning")
            return
        is_url_text = self._current_source == "url_text" or self._last_fetch.get("source") == "url_text"
        default = f"{'url_text' if is_url_text else 'api_batch'}_results.{fmt}"
        filetypes = [("JSON", "*.json")] if fmt == "json" else [("CSV", "*.csv")]
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("api_export")
        title_prefix = "URL 文本" if is_url_text else "接口"
        path = filedialog.asksaveasfilename(
            parent=self, title=f"导出{title_prefix}提取结果 {fmt.upper()}", initialdir=initial or None,
            initialfile=default, defaultextension="." + fmt, filetypes=filetypes,
        )
        if not path:
            return
        try:
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "api_export")
                self.config.save()
            self._export_to_path(path, fmt)
        except Exception as exc:  # noqa: BLE001
            self.log(f"导出接口提取结果失败：{exc}")
            self.toast(f"导出失败：{exc}", kind="error")

    def _export_to_path(self, path: str, fmt: str, reveal: bool = True) -> str:
        """把当前结果写入指定 JSON/CSV 文件，并更新界面上的导出文件位置。

        Args:
            path: 目标文件路径。
            fmt: ``json`` 或 ``csv``。
            reveal: 写入成功后是否在系统文件管理器中定位该文件。
        """
        target = Path(path).expanduser().resolve()
        target.parent.mkdir(parents=True, exist_ok=True)
        if fmt == "json":
            public_results = [
                {k: v for k, v in record.items() if k != "preview_path"}
                for record in self._results
            ]
            payload = {
                "summary": self._last_summary,
                "fetch": self._last_fetch,
                "results": public_results,
            }
            target.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        else:
            keys = ["index", "status", "url", "text", "algorithm", "algorithm_name", "extended",
                    "confidence", "frame_bits", "block_count", "width", "height", "size_bytes",
                    "elapsed_ms", "error"]
            with open(target, "w", newline="", encoding="utf-8-sig") as fh:
                writer = csv.DictWriter(fh, fieldnames=keys, extrasaction="ignore")
                writer.writeheader()
                for row in self._results:
                    writer.writerow(row)
        self._last_export_path = str(target)
        try:
            self.export_path_var.set(middle_ellipsis(str(target), 68))
            self.open_export_btn.configure(state="normal")
            self.reveal_export_btn.configure(state="normal")
        except (tk.TclError, AttributeError):
            pass
        source_label = "URL 文本" if self._current_source == "url_text" else "接口"
        self.log(f"{source_label}提取结果已导出：{target}")
        self.toast(f"已导出：{target.name}", kind="success", duration=3600)
        if reveal:
            reveal_path_external(target)
        return str(target)

    def _open_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", kind="warning")
            return
        target = Path(self._last_export_path)
        if not target.exists():
            self.toast(f"导出文件不存在：{target}", kind="error")
            return
        open_path_external(target)

    def _reveal_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", kind="warning")
            return
        target = Path(self._last_export_path)
        if not target.exists():
            self.toast(f"导出文件不存在：{target}", kind="error")
            return
        reveal_path_external(target)