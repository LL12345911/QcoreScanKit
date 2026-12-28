"""批量处理页签：批量提取/生成水印、递归添加目录、进度与取消、结果导出。"""

from __future__ import annotations

import csv
import json
import time
from pathlib import Path

from tkinter import filedialog, ttk
import tkinter as tk

from PIL import Image

from .. import watermark
from ..errors import WatermarkOptions
from .chooser import (
    IMAGE_EXTS, ImageAndDirectoryChooser, directory_image_entries, merge_entries,
)
from .common import (
    BaseTab, ImagePreview, PathPicker, ScrollableFrame, copy_to_clipboard, format_bytes,
    is_image_path, make_text, middle_ellipsis, open_path_external, parse_float, parse_int,
    reveal_path_external, save_image_smart,
)


class BatchTab(BaseTab):
    title = "批量处理"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme, padding=0)
        scroll.pack(fill="both", expand=True)
        outer = ttk.Frame(scroll.inner, padding=20)
        outer.pack(fill="both", expand=True)
        ttk.Label(outer, text="批量提取 / 生成水印", style="Title.TLabel").pack(anchor="w")
        ttk.Label(outer, text="支持选择目录和图片（自动递归遍历子目录），批量生成时保留子目录结构；后台线程处理并显示进度，可取消与导出 JSON/CSV。",
                  style="Subtitle.TLabel", wraplength=800, justify="left").pack(anchor="w", pady=(2, 10))

        self._results: list[dict] = []
        self._result_items: dict[str, dict] = {}
        self._last_export_path: str | None = None

        top = ttk.Frame(outer)
        top.pack(fill="x")
        bottom = ttk.Frame(outer)
        bottom.pack(fill="both", expand=True, pady=(10, 0))

        # 上：文件列表
        files_box = ttk.Labelframe(top, text="待处理文件", padding=10)
        files_box.pack(fill="x", pady=(0, 10))
        btn_row = ttk.Frame(files_box)
        btn_row.pack(fill="x", pady=(0, 6))
        ttk.Button(btn_row, text="选择目录/图片…", style="Accent.TButton",
                   command=self._choose_dir_or_images).pack(side="left")
        ttk.Button(btn_row, text="添加图片…", command=self._add_files).pack(side="left", padx=(6, 0))
        ttk.Button(btn_row, text="添加目录…", command=self._add_dir).pack(side="left", padx=(6, 0))
        ttk.Button(btn_row, text="移除选中", command=self._remove_selected).pack(side="left", padx=(6, 0))
        ttk.Button(btn_row, text="清空", command=self._clear_files).pack(side="left", padx=(6, 0))
        self.count_var = tk.StringVar(value="已添加 0 个文件")
        ttk.Label(files_box, textvariable=self.count_var, style="Muted.TLabel").pack(anchor="w", pady=(0, 4))

        tree_wrap = ttk.Frame(files_box)
        tree_wrap.pack(fill="both", expand=True)
        self._sort_state: tuple[str, bool] = ("", False)
        self.file_tree = ttk.Treeview(tree_wrap, columns=("name", "path", "rel"),
                                      show="headings", height=3)
        self.file_tree.heading("name", text="文件名 ↕", command=lambda: self._sort_by("name"))
        self.file_tree.heading("path", text="完整路径 ↕", command=lambda: self._sort_by("path"))
        self.file_tree.heading("rel", text="输出相对路径（生成时保留子目录）↕", command=lambda: self._sort_by("rel"))
        self.file_tree.column("name", width=150, stretch=False)
        self.file_tree.column("path", width=340, stretch=True)
        self.file_tree.column("rel", width=220, stretch=True)
        vsb = ttk.Scrollbar(tree_wrap, orient="vertical", command=self.file_tree.yview)
        xsb = ttk.Scrollbar(tree_wrap, orient="horizontal", command=self.file_tree.xview)
        self.file_tree.configure(yscrollcommand=vsb.set, xscrollcommand=xsb.set)
        self.file_tree.pack(side="left", fill="both", expand=True)
        vsb.pack(side="right", fill="y")
        xsb.pack(side="bottom", fill="x")
        self.empty_label = tk.Label(tree_wrap, text="尚未添加文件\n\n点击“选择目录 / 图片…”可同时选择目录与图片，并递归遍历子目录",
                                    justify="center", font=(self.theme.ui_font, 11))
        self.theme.register(self.empty_label, "surface")
        try:
            self.empty_label.configure(fg=self.theme.palette["muted"])
        except tk.TclError:
            pass
        self.empty_label.place(relx=0.5, rely=0.5, anchor="center")
        self.file_tree.bind("<<TreeviewSelect>>", lambda *_: self._refresh_count())
        ttk.Label(files_box, text="提示：自动遍历子目录图片；“选择目录 / 图片…”可同时多选目录与图片（Command/Ctrl 或 Shift 多选）；点击列头可排序。",
                  style="Muted.TLabel", wraplength=800, justify="left").pack(anchor="w", pady=(4, 0))
        self._files: list[str] = []
        self._rel_paths: dict[str, str] = {}
        self._last_browse_dir: str = str(Path.home())

        # 中：参数
        cfg = ttk.Labelframe(top, text="批量操作设置", padding=10)
        cfg.pack(fill="x")
        row1 = ttk.Frame(cfg)
        row1.pack(fill="x")
        ttk.Label(row1, text="批量操作").pack(side="left")
        self.operation = ttk.Combobox(row1, state="readonly", width=20,
                                      values=("批量提取水印", "批量生成水印"))
        self.operation.current(0)
        self.operation.pack(side="left", padx=(8, 14))
        self.operation.bind("<<ComboboxSelected>>", lambda *_: self._sync_operation())
        self.overwrite = tk.BooleanVar(value=False)
        ttk.Checkbutton(row1, text="覆盖已存在输出文件", variable=self.overwrite).pack(side="left")

        row_out = ttk.Frame(cfg)
        row_out.pack(fill="x", pady=(8, 0))
        self.output_dir = PathPicker(row_out, self.theme, "输出目录", mode="dir",
                                     on_change=lambda *_: self._save_config())
        self.output_dir.pack(fill="x")

        row2 = ttk.Frame(cfg)
        row2.pack(fill="x", pady=(8, 0))
        ttk.Label(row2, text="载荷模板").pack(side="left")
        self.payload_template = tk.StringVar(value="QcoreScanKit-{name}-{index}")
        self.payload_entry = ttk.Entry(row2, textvariable=self.payload_template)
        self.payload_entry.pack(side="left", fill="x", expand=True, padx=(8, 0))
        self.payload_template.trace_add("write", lambda *_: self._refresh_template_validation())

        row3 = ttk.Frame(cfg)
        row3.pack(fill="x", pady=(8, 0))
        ttk.Label(row3, text="生成算法").pack(side="left")
        self.algorithm = ttk.Combobox(row3, state="readonly", width=18,
                                      values=("自动（按长度）", "标准 DCT", "抗攻击盲水印"))
        self.algorithm.current(0)
        self.algorithm.pack(side="left", padx=(8, 12))
        ttk.Label(row3, text="载体尺寸").pack(side="left")
        self.gen_w = tk.StringVar(value="600")
        self.gen_h = tk.StringVar(value="600")
        self.gen_w_entry = ttk.Entry(row3, textvariable=self.gen_w, width=6)
        self.gen_w_entry.pack(side="left", padx=(8, 4))
        ttk.Label(row3, text="×").pack(side="left")
        self.gen_h_entry = ttk.Entry(row3, textvariable=self.gen_h, width=6)
        self.gen_h_entry.pack(side="left", padx=(4, 12))
        ttk.Label(row3, text="强度").pack(side="left")
        self.gen_strength = tk.StringVar(value="24")
        self.gen_strength_entry = ttk.Entry(row3, textvariable=self.gen_strength, width=6)
        self.gen_strength_entry.pack(side="left", padx=(8, 0))

        row_gen = ttk.Frame(cfg)
        row_gen.pack(fill="x", pady=(8, 0))
        ttk.Label(row_gen, text="生成方式").pack(side="left")
        self.generate_mode = ttk.Combobox(
            row_gen, state="readonly", width=30,
            values=("在所选图片上嵌入水印（保留原图尺寸）", "按载体尺寸新建空白载体图"),
        )
        self.generate_mode.current(0)
        self.generate_mode.pack(side="left", padx=(8, 12))
        ttk.Label(row_gen, text="嵌入保留原图内容与尺寸；新建按上方尺寸生成。",
                  style="Muted.TLabel", wraplength=420, justify="left").pack(side="left")
        self.generate_mode.bind("<<ComboboxSelected>>", lambda *_: self._on_generate_mode_changed())

        ttk.Label(cfg, text="占位符：{name}=文件名（不含扩展名），{index}=序号（从 1 开始），{ext}=扩展名。\n批量生成输出路径：输出目录 / 所选目录名 / 子目录 / 文件名_watermarked.png（不覆盖源目录）。",
                  style="Muted.TLabel", wraplength=800, justify="left").pack(anchor="w", pady=(6, 0))

        act = ttk.Frame(cfg)
        act.pack(fill="x", pady=(10, 0))
        self.run_btn = ttk.Button(act, text="开始批量处理", style="Accent.TButton", command=self._start)
        self.run_btn.pack(side="left")
        self.cancel_btn = ttk.Button(act, text="取消", state="disabled", command=self._cancel)
        self.cancel_btn.pack(side="left", padx=(8, 0))
        self.export_json_btn = ttk.Button(act, text="导出 JSON…", state="disabled",
                                          command=lambda: self._export("json"))
        self.export_json_btn.pack(side="left", padx=(8, 0))
        self.export_csv_btn = ttk.Button(act, text="导出 CSV…", state="disabled",
                                         command=lambda: self._export("csv"))
        self.export_csv_btn.pack(side="left", padx=(8, 0))
        self.open_dir_btn = ttk.Button(act, text="打开输出目录", style="Small.TButton",
                                       command=self._open_output_dir)
        self.open_dir_btn.pack(side="left", padx=(8, 0))
        self.progress = ttk.Progressbar(act, mode="determinate", maximum=100)
        self.progress.pack(side="left", fill="x", expand=True, padx=(14, 0))
        self.error_var = tk.StringVar(value="")
        self.error_label = ttk.Label(cfg, textvariable=self.error_var, style="Error.TLabel", wraplength=800, justify="left")
        self.error_label.pack(anchor="w", pady=(4, 0))
        self.progress_var = tk.StringVar(value="就绪")
        ttk.Label(cfg, textvariable=self.progress_var, style="Muted.TLabel").pack(anchor="w", pady=(4, 0))

        # 下：结果
        res_box = ttk.Labelframe(bottom, text="处理结果", padding=10)
        res_box.pack(fill="both", expand=True)
        res_tools = ttk.Frame(res_box)
        res_tools.pack(fill="x", pady=(0, 6))
        self.only_failed = tk.BooleanVar(value=False)
        ttk.Checkbutton(res_tools, text="只看失败/跳过", variable=self.only_failed,
                        command=self._refresh_result_view).pack(side="left")
        ttk.Button(res_tools, text="重试失败项", style="Small.TButton",
                   command=self._retry_failed).pack(side="left", padx=(8, 0))
        self.result_count_var = tk.StringVar(value="共 0 项结果（成功 0 / 失败 0 / 跳过 0）")
        ttk.Label(res_tools, textvariable=self.result_count_var, style="Muted.TLabel").pack(side="right")

        export_bar = ttk.Frame(res_box)
        export_bar.pack(fill="x", pady=(0, 6))
        ttk.Label(export_bar, text="导出文件：", style="Muted.TLabel").pack(side="left")
        self.export_path_var = tk.StringVar(value="尚未导出")
        ttk.Label(export_bar, textvariable=self.export_path_var, style="Muted.TLabel").pack(
            side="left", fill="x", expand=True, padx=(2, 8))
        self.open_export_btn = ttk.Button(export_bar, text="打开文件", style="Small.TButton",
                                          state="disabled", command=self._open_export_file)
        self.open_export_btn.pack(side="right")
        self.reveal_export_btn = ttk.Button(export_bar, text="打开所在目录", style="Small.TButton",
                                            state="disabled", command=self._reveal_export_file)
        self.reveal_export_btn.pack(side="right", padx=(0, 6))

        split = ttk.Frame(res_box, height=440)
        split.pack(fill="both", expand=True)
        split.grid_propagate(False)
        split.columnconfigure(0, weight=1)
        split.columnconfigure(1, weight=0)
        split.rowconfigure(0, weight=1)
        wrap = ttk.Frame(split)
        wrap.grid(row=0, column=0, sticky="nsew")
        self.result_tree = ttk.Treeview(wrap, columns=("file", "status", "summary", "output"),
                                        show="headings", height=5)
        for col, text, width, stretch in (
            ("file", "文件", 130, False), ("status", "状态", 56, False),
            ("summary", "识别/生成结果或错误", 250, True), ("output", "输出文件", 160, True),
        ):
            self.result_tree.heading(col, text=text)
            self.result_tree.column(col, width=width, stretch=stretch)
        ysb = ttk.Scrollbar(wrap, orient="vertical", command=self.result_tree.yview)
        xsb = ttk.Scrollbar(wrap, orient="horizontal", command=self.result_tree.xview)
        self.result_tree.configure(yscrollcommand=ysb.set, xscrollcommand=xsb.set)
        self.result_tree.grid(row=0, column=0, sticky="nsew")
        ysb.grid(row=0, column=1, sticky="ns")
        xsb.grid(row=1, column=0, sticky="ew")
        wrap.rowconfigure(0, weight=1)
        wrap.columnconfigure(0, weight=1)
        self.result_tree.bind("<Double-1>", self._on_result_double_click)
        self.result_tree.bind("<<TreeviewSelect>>", self._on_result_select)

        detail = ttk.Frame(split, width=360)
        detail.grid(row=0, column=1, sticky="nsew", padx=(10, 0))
        detail.pack_propagate(False)
        detail_bar = ttk.Frame(detail)
        detail_bar.pack(fill="x")
        ttk.Label(detail_bar, text="结果详情", style="Section.TLabel").pack(side="left")
        self.open_result_btn = ttk.Button(detail_bar, text="打开文件", style="Small.TButton",
                                          state="disabled", command=self._open_selected_file)
        self.open_result_btn.pack(side="right")
        self.copy_result_btn = ttk.Button(detail_bar, text="复制水印/载荷", style="Small.TButton",
                                          state="disabled", command=self._copy_selected_result)
        self.copy_result_btn.pack(side="right", padx=(0, 6))
        preview_holder = ttk.Frame(detail, height=170)
        preview_holder.pack(fill="x", pady=(6, 6))
        preview_holder.pack_propagate(False)
        self.result_preview = ImagePreview(
            preview_holder, self.theme, max_size=(340, 120),
            empty_text="暂无图片预览\n\n选中结果可查看原图或生成结果",
        )
        self.result_preview.pack(fill="both", expand=True)
        self.result_detail_text = make_text(detail, self.theme, height=8, wrap="word")
        self.result_detail_text.pack(fill="both", expand=True)
        self._set_detail_text("在左侧选择一条结果，可查看图片预览、完整水印文本或输出文件信息。")

        self.algorithm.bind("<<ComboboxSelected>>", lambda *_: self._save_config())
        self.gen_w.trace_add("write", lambda *_: self._save_config())
        self.gen_h.trace_add("write", lambda *_: self._save_config())
        self.gen_strength.trace_add("write", lambda *_: self._save_config())
        self._apply_config()
        self._sync_operation()
        self.refresh_results_buttons()
        self._refresh_count()

    # ------------------------------------------------------------------ 配置
    def _apply_config(self):
        if self.config is None:
            return
        recent = self.config.recent_dir("dir")
        if recent:
            self._last_browse_dir = recent
        section = self.config.get("batch", {}) or {}
        try:
            op = int(section.get("operation", 0))
            if 0 <= op <= 1:
                self.operation.current(op)
            self.overwrite.set(bool(section.get("overwrite", False)))
            if section.get("payload_template"):
                self.payload_template.set(str(section.get("payload_template")))
            algo = int(section.get("algorithm", 0))
            if 0 <= algo <= 2:
                self.algorithm.current(algo)
            gen_mode = int(section.get("generate_mode", 0))
            if 0 <= gen_mode <= 1:
                self.generate_mode.current(gen_mode)
            self.gen_w.set(str(section.get("width", "600")))
            self.gen_h.set(str(section.get("height", "600")))
            self.gen_strength.set(str(section.get("strength", "24")))
            out_dir = section.get("output_dir", "") or self.config.get("default_output_dir", "")
            if out_dir:
                self.output_dir.set(str(out_dir))
        except Exception:  # noqa: BLE001
            pass

    def _save_config(self):
        if self.config is None or not hasattr(self, "output_dir"):
            return
        self.config.update_section(
            "batch",
            operation=self.operation.current() if hasattr(self, "operation") else 0,
            overwrite=bool(self.overwrite.get()) if hasattr(self, "overwrite") else False,
            payload_template=self.payload_template.get() if hasattr(self, "payload_template") else "",
            algorithm=self.algorithm.current() if hasattr(self, "algorithm") else 0,
            generate_mode=self.generate_mode.current() if hasattr(self, "generate_mode") else 0,
            width=self.gen_w.get() if hasattr(self, "gen_w") else "600",
            height=self.gen_h.get() if hasattr(self, "gen_h") else "600",
            strength=self.gen_strength.get() if hasattr(self, "gen_strength") else "24",
            output_dir=self.output_dir.get() if hasattr(self, "output_dir") else "",
        )
        self.config.save()

    # ------------------------------------------------------------------ 文件管理
    def _refresh_count(self):
        selected = len(self.file_tree.selection()) if hasattr(self, "file_tree") else 0
        text = f"已添加 {len(self._files)} 个文件"
        if selected:
            text += f" · 已选 {selected} 项"
        self.count_var.set(text)
        if hasattr(self, "empty_label"):
            try:
                if self._files:
                    self.empty_label.place_forget()
                else:
                    self.empty_label.place(relx=0.5, rely=0.5, anchor="center")
                    self.empty_label.lift()
            except tk.TclError:
                pass

    def _rebuild_file_tree(self):
        self.file_tree.delete(*self.file_tree.get_children())
        for resolved in self._files:
            rel = self._rel_paths.get(resolved, Path(resolved).name)
            self.file_tree.insert("", "end", values=(Path(resolved).name, resolved, rel))
        self._refresh_count()

    def _sort_by(self, column: str):
        if not self._files:
            return
        same = self._sort_state[0] == column
        reverse = (not self._sort_state[1]) if same else False
        self._sort_state = (column, reverse)

        def key(path: str):
            if column == "name":
                return Path(path).name.casefold()
            if column == "path":
                return path.casefold()
            return self._rel_paths.get(path, "").casefold()

        self._files.sort(key=key, reverse=reverse)
        self._rebuild_file_tree()

    def _refresh_template_validation(self):
        if not hasattr(self, "error_var"):
            return
        template = self.payload_template.get()
        try:
            template.format(name="sample", index=1, ext="png")
            if self.error_var.get().startswith("载荷模板"):
                self.error_var.set("")
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"载荷模板格式非法（仅支持 {{name}}/{{index}}/{{ext}}）：{exc}")

    def _add_entries(self, entries: list[tuple[str, str]]) -> int:
        """按 `(绝对路径, 相对输出路径)` 去重加入列表，返回实际新增数量。"""
        added_entries, added = merge_entries(self._rel_paths, entries)
        for resolved, rel_path in added_entries:
            self._files.append(resolved)
            self.file_tree.insert("", "end", values=(Path(resolved).name, resolved, rel_path))
        self._refresh_count()
        if added:
            self.log(f"批量列表新增 {added} 个文件，共 {len(self._files)} 个")
        return added

    def _add_paths(self, paths, directory_root: str | None = None):
        """添加图片路径列表；指定 directory_root 时按该目录递归扫描并保留相对结构。"""
        entries: list[tuple[str, str]] = []
        if directory_root:
            entries = directory_image_entries(directory_root, recursive=True)
        else:
            for p in paths:
                candidate = Path(p).expanduser()
                if candidate.is_file() and candidate.suffix.lower() in IMAGE_EXTS:
                    resolved = str(candidate.resolve())
                    entries.append((resolved, candidate.name))
        self._add_entries(entries)

    def on_drop_paths(self, paths: list[str]) -> bool:
        """处理拖入的图片与目录：图片直接加入列表，目录递归遍历全部子目录。"""
        entries: list[tuple[str, str]] = []
        dir_count = 0
        for raw in paths or []:
            try:
                candidate = Path(str(raw)).expanduser()
            except OSError:
                continue
            if candidate.is_dir():
                dir_entries = directory_image_entries(candidate, recursive=True)
                if dir_entries:
                    entries.extend(dir_entries)
                    dir_count += 1
                    if self.config is not None:
                        self.config.push_recent_dir(str(candidate.resolve()), "dir")
            elif is_image_path(candidate):
                entries.append((str(candidate.resolve()), candidate.name))
        added = self._add_entries(entries)
        if added:
            extra = f"（含 {dir_count} 个目录）" if dir_count else ""
            self.toast(f"已拖入添加 {added} 张图片{extra}", kind="success")
            self.log(f"拖入添加 {added} 张图片{extra}，当前共 {len(self._files)} 个文件")
            return True
        if paths:
            self.log("拖入的文件/目录中没有找到支持的图片")
            self.toast("拖入的内容中没有找到支持的图片文件", kind="warning")
        return False

    def _add_directory_recursive(self, directory: str) -> int:
        """递归遍历目录及其子目录并添加全部图片，返回新增数量。"""
        entries = directory_image_entries(directory, recursive=True)
        if not entries:
            self.log(f"目录（含子目录）下未找到支持的图片：{directory}")
            self.toast("所选目录（含子目录）下没有找到支持的图片文件", kind="warning")
            return 0
        self._last_browse_dir = str(Path(directory).expanduser().resolve())
        if self.config is not None:
            self.config.push_recent_dir(self._last_browse_dir, "dir")
        added = self._add_entries(entries)
        if added:
            self.toast(f"已递归添加 {added} 张图片", kind="success")
        return added

    def _choose_dir_or_images(self):
        """打开统一选择对话框：可同时多选目录与图片，目录自动递归子目录。"""
        chooser = ImageAndDirectoryChooser(self, self.theme, initial_dir=self._last_browse_dir)
        entries = chooser.show()
        self._last_browse_dir = str(chooser.current_dir)
        if entries:
            added = self._add_entries(entries)
            if added:
                self.toast(f"已添加 {added} 张图片", kind="success")
        else:
            self.toast("未选择任何图片", kind="info")

    def _add_files(self):
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("image") or self._last_browse_dir or None
        paths = filedialog.askopenfilenames(
            parent=self, title="选择图片文件", initialdir=initial or None,
            filetypes=[("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif"), ("所有文件", "*.*")])
        if paths:
            self._add_paths(paths)
            if self.config is not None:
                self.config.push_recent_dir(Path(paths[0]).parent, "image")

    def _add_dir(self):
        initial = self._last_browse_dir or (self.config.recent_dir("dir") if self.config else None)
        directory = filedialog.askdirectory(parent=self, title="选择目录（递归添加子目录内图片）",
                                            initialdir=initial or None)
        if not directory:
            return
        added = self._add_directory_recursive(directory)
        if added:
            self.toast(f"已递归添加 {added} 张图片", kind="success")

    def _remove_selected(self):
        selected = set(self.file_tree.selection())
        if not selected:
            self.toast("请先选中要移除的文件", kind="warning")
            return
        for item in selected:
            self.file_tree.delete(item)
        self._files = [self.file_tree.item(i, "values")[1]
                       for i in self.file_tree.get_children()]
        keep = set(self._files)
        self._rel_paths = {path: rel for path, rel in self._rel_paths.items() if path in keep}
        self._refresh_count()
        self.log(f"已移除 {len(selected)} 个文件，剩余 {len(self._files)} 个")

    def _clear_files(self):
        if not self._files:
            return
        self.file_tree.delete(*self.file_tree.get_children())
        self._files.clear()
        self._rel_paths.clear()
        self._refresh_count()
        self.log("已清空待处理文件列表")

    def _sync_operation(self):
        generating = self.operation.current() == 1
        embed_source = hasattr(self, "generate_mode") and self.generate_mode.current() == 0
        state = "normal" if generating else "disabled"
        for widget in (self.payload_entry, self.gen_strength_entry):
            widget.configure(state=state)
        self.algorithm.configure(state="readonly" if generating else "disabled")
        dims_state = "normal" if (generating and not embed_source) else "disabled"
        for widget in (self.gen_w_entry, self.gen_h_entry):
            widget.configure(state=dims_state)

    def _on_generate_mode_changed(self) -> None:
        self._save_config()
        self._sync_operation()

    # ------------------------------------------------------------------ 执行
    def _validate_generate(self):
        payload_template = self.payload_template.get()
        try:
            payload_template.format(name="sample", index=1, ext="png")
        except Exception as exc:  # noqa: BLE001
            raise ValueError(f"载荷模板格式非法（仅支持 {{name}}/{{index}}/{{ext}}）：{exc}") from exc
        embed_source = self.generate_mode.current() == 0
        w = h = 0
        if not embed_source:
            w = parse_int(self.gen_w.get(), "宽度")
            h = parse_int(self.gen_h.get(), "高度")
            if w <= 0 or h <= 0:
                raise ValueError("生成尺寸必须大于 0")
        strength = parse_float(self.gen_strength.get(), "强度")
        if not (8.0 <= strength <= 64.0):
            raise ValueError("强度需在 8..64 之间")
        out_dir = self.output_dir.get()
        if not out_dir:
            raise ValueError("请选择批量生成输出目录")
        Path(out_dir).mkdir(parents=True, exist_ok=True)
        return payload_template, w, h, strength, out_dir, embed_source

    def _start(self):
        self.error_var.set("")
        if not self._files:
            self.error_var.set("请先添加待处理文件：点击“选择目录 / 图片…”或“添加目录（递归）…”")
            self.toast("请先添加待处理文件", kind="warning")
            return
        if self.app.busy:
            self.toast("已有任务正在运行，请等待完成或取消", kind="warning")
            return
        generating = self.operation.current() == 1
        try:
            if generating:
                gen_cfg = self._validate_generate()
            else:
                gen_cfg = None
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(str(exc))
            self.toast(f"参数错误：{exc}", kind="error")
            return
        self._save_config()
        files = list(self._files)
        rel_paths = {path: self._rel_paths.get(path, Path(path).name) for path in files}
        overwrite = bool(self.overwrite.get())
        algo_mode = self.algorithm.current()
        self._results.clear()
        self._result_items = {}
        self.result_tree.delete(*self.result_tree.get_children())
        self._reset_export_state()
        self._clear_selected_detail()
        self.refresh_results_buttons()
        self._refresh_result_view()
        self.progress["value"] = 0
        self.progress_var.set(f"开始处理 0/{len(files)}")
        self.error_var.set("")
        cancel_event = self.app.cancel_event
        cancel_event.clear()

        def worker():
            total = len(files)
            completed = 0
            local_results: list[dict] = []
            scheduled_outputs: set[str] = set()
            for index, file_path in enumerate(files, start=1):
                if cancel_event.is_set():
                    break
                rel_path = rel_paths.get(file_path, Path(file_path).name)
                started = time.perf_counter()
                record = {"file": file_path, "name": Path(file_path).name, "relative": rel_path,
                          "index": index, "status": "成功", "summary": "", "output": "", "error": "",
                          "text": "", "payload": "", "algorithm": None, "algorithm_name": "",
                          "extended": False, "confidence": 0.0, "frame_bits": 0, "block_count": 0,
                          "width": 0, "height": 0, "elapsed_ms": 0}
                try:
                    if generating:
                        payload_template, w, h, strength, out_dir, embed_source = gen_cfg
                        src = Path(file_path)
                        payload = payload_template.format(name=src.stem, index=index, ext=src.suffix.lstrip("."))
                        if algo_mode == 0:
                            algorithm = 1 if len(payload.encode("utf-8")) > watermark.MAX_PAYLOAD_BYTES else 0
                        elif algo_mode == 2:
                            algorithm = 1
                        else:
                            algorithm = 0
                        rel_parent = Path(rel_path).parent
                        out_folder = Path(out_dir) / rel_parent if str(rel_parent) not in ("", ".") else Path(out_dir)
                        out_path = out_folder / f"{src.stem}_watermarked.png"
                        dedupe_index = 2
                        while str(out_path.resolve()) in scheduled_outputs:
                            out_path = out_folder / f"{src.stem}_watermarked_{dedupe_index}.png"
                            dedupe_index += 1
                        scheduled_outputs.add(str(out_path.resolve()))
                        record["text"] = payload
                        record["payload"] = payload
                        record["algorithm"] = algorithm
                        record["algorithm_name"] = "抗攻击盲水印" if algorithm == 1 else "标准 DCT"
                        if out_path.exists() and not overwrite:
                            record["status"] = "跳过"
                            record["summary"] = f"输出已存在且未启用覆盖：{out_path.name}"
                            record["output"] = str(out_path)
                        else:
                            opts = WatermarkOptions(strength=strength, algorithm=algorithm, luma_only=False)
                            if embed_source:
                                with Image.open(file_path) as img:
                                    img.load()
                                    out_img = watermark.embed_image(img, payload, opts)
                            else:
                                out_img = watermark.create_carrier_image(payload, w, h, opts)
                            out_w, out_h = out_img.size
                            record["width"] = int(out_w)
                            record["height"] = int(out_h)
                            saved = save_image_smart(out_img, str(out_path))
                            mode_text = "嵌入原图" if embed_source else "新建载体"
                            record["summary"] = (f"载荷={payload!r} algorithm={algorithm} "
                                                 f"size={out_w}×{out_h} · {mode_text}")
                            record["output"] = saved
                    else:
                        with Image.open(file_path) as img:
                            img.load()
                            width, height = img.size
                            record["width"] = int(width)
                            record["height"] = int(height)
                            res = watermark.extract(img, error_on_failure=True)
                        if res is None:
                            record["status"] = "失败"
                            record["summary"] = "未检测到水印"
                            record["error"] = "未检测到水印"
                        else:
                            record["summary"] = (f"text={res.text!r} algorithm={res.algorithm} "
                                                 f"extended={res.extended} confidence={res.confidence:.4f}")
                            record["text"] = res.text
                            record["algorithm"] = res.algorithm
                            record["algorithm_name"] = "标准 DCT" if int(res.algorithm) == 0 else "抗攻击盲水印"
                            record["extended"] = res.extended
                            record["confidence"] = res.confidence
                            record["frame_bits"] = int(getattr(res, "frame_bits", 0) or 0)
                            record["block_count"] = int(getattr(res, "block_count", 0) or 0)
                except Exception as exc:  # noqa: BLE001
                    record["status"] = "失败"
                    record["summary"] = getattr(exc, "message", str(exc))
                    record["error"] = str(exc)
                record["elapsed_ms"] = int((time.perf_counter() - started) * 1000)
                completed += 1
                local_results.append(record)
                self.app.post(lambda rec=record: self._append_result(rec))
                self.app.post_progress(completed / total, f"处理中 {completed}/{total}：{Path(file_path).name}")
            return {"completed": completed, "total": total, "cancelled": cancel_event.is_set(),
                    "results": local_results}

        self.run_btn.configure(state="disabled")
        self.cancel_btn.configure(state="normal")
        self.run_task("批量处理", worker, on_success=self._on_done,
                      on_error=self._on_error, cancelable=True)

    def _cancel(self):
        self.app.cancel_event.set()
        self.progress_var.set("正在取消…完成当前项后停止")
        self.log("已请求取消批量任务")

    def _passes_result_filter(self, record: dict) -> bool:
        return not (bool(self.only_failed.get()) and record.get("status") == "成功")

    def _insert_result_row(self, record: dict) -> None:
        iid = self.result_tree.insert("", "end", values=(
            record.get("name", ""), record.get("status", "成功"),
            record.get("summary", ""), record.get("output", ""),
        ))
        self._result_items[iid] = record

    def _append_result(self, record: dict):
        self._results.append(record)
        if self._passes_result_filter(record):
            self._insert_result_row(record)
            children = self.result_tree.get_children()
            if children:
                self.result_tree.see(children[-1])
        self._set_result_count()
        self.refresh_results_buttons()

    def _set_result_count(self) -> None:
        stats = {"成功": 0, "失败": 0, "跳过": 0}
        for rec in self._results:
            status = rec.get("status", "成功")
            stats[status] = stats.get(status, 0) + 1
        if hasattr(self, "result_count_var"):
            self.result_count_var.set(
                f"共 {len(self._results)} 项结果（成功 {stats.get('成功', 0)} / 失败 {stats.get('失败', 0)} / 跳过 {stats.get('跳过', 0)}）"
            )

    def refresh_results_buttons(self):
        has_results = bool(getattr(self, "_results", []))
        state = "normal" if has_results else "disabled"
        for btn in (getattr(self, "export_json_btn", None), getattr(self, "export_csv_btn", None)):
            if btn is not None:
                btn.configure(state=state)

    def _refresh_result_view(self):
        if not hasattr(self, "result_tree"):
            return
        selected = self._selected_result_record()
        selected_file = selected.get("file") if selected else None
        self.result_tree.delete(*self.result_tree.get_children())
        self._result_items = {}
        for rec in self._results:
            if self._passes_result_filter(rec):
                self._insert_result_row(rec)
        self._set_result_count()
        self.refresh_results_buttons()
        # 尽量保持筛选前选中的记录
        if selected_file:
            for iid, rec in self._result_items.items():
                if rec.get("file") == selected_file:
                    self.result_tree.selection_set(iid)
                    self.result_tree.focus(iid)
                    self._on_result_select()
                    return
        if self._result_items:
            first = next(iter(self._result_items))
            self.result_tree.selection_set(first)
            self.result_tree.focus(first)
            self._on_result_select()
        else:
            self._clear_selected_detail()

    # ------------------------------------------------------------------ 选中结果详情
    def _selected_result_record(self):
        if not hasattr(self, "result_tree"):
            return None
        selection = self.result_tree.selection()
        item = selection[0] if selection else self.result_tree.focus()
        return self._result_items.get(item)

    def _set_detail_text(self, text: str) -> None:
        if not hasattr(self, "result_detail_text"):
            return
        try:
            self.result_detail_text.configure(state="normal")
            self.result_detail_text.delete("1.0", "end")
            self.result_detail_text.insert("1.0", text or "")
            self.result_detail_text.configure(state="disabled")
        except tk.TclError:
            pass

    def _clear_selected_detail(self) -> None:
        self._set_detail_text("在左侧选择一条结果，可查看图片预览、完整水印文本或输出文件信息。")
        try:
            self.result_preview.clear()
            self.result_preview.info_var.set("")
            self.copy_result_btn.configure(state="disabled")
            self.open_result_btn.configure(state="disabled")
        except (tk.TclError, AttributeError):
            pass

    def _update_result_preview(self, record: dict) -> None:
        output = str(record.get("output") or "")
        source = str(record.get("file") or "")
        target = Path(output) if output and Path(output).is_file() else (
            Path(source) if source and Path(source).is_file() else None
        )
        if target is None:
            self._clear_selected_detail()
            return
        try:
            self.result_preview.set_image(target)
            parts = []
            if record.get("width") and record.get("height"):
                parts.append(f"{record.get('width')} × {record.get('height')} 像素")
            parts.append("生成结果" if output and Path(output).is_file() else "原图")
            if record.get("size_bytes"):
                parts.append(format_bytes(int(record.get("size_bytes", 0) or 0)))
            self.result_preview.info_var.set(" · ".join(parts))
        except Exception as exc:  # noqa: BLE001
            self._clear_selected_detail()
            self.result_preview.info_var.set(f"预览失败：{exc}")

    def _on_result_select(self, _event=None) -> None:
        record = self._selected_result_record()
        if not record:
            self._clear_selected_detail()
            return
        self._update_result_preview(record)
        status = str(record.get("status", "成功"))
        output = str(record.get("output") or "")
        lines: list[str] = []
        if output:
            lines.append(f"生成载荷：{record.get('text') or record.get('payload') or ''}")
            lines.append(f"输出文件：{output}")
            lines.append(f"源文件：{record.get('file', '')}")
            lines.append(f"算法：{record.get('algorithm_name', '')}"
                         + (f"（algorithm={record.get('algorithm')}）" if record.get("algorithm") is not None else ""))
        elif record.get("text"):
            lines.append(f"水印文本：{record['text']}")
            lines.append(f"源文件：{record.get('file', '')}")
            if record.get("algorithm") is not None:
                lines.append(f"算法：{record.get('algorithm_name', '')}（algorithm={record.get('algorithm')}）")
            lines.append(f"置信度：{float(record.get('confidence', 0.0) or 0.0):.4f} · "
                         f"扩展帧：{'是' if record.get('extended') else '否'}")
        else:
            lines.append(f"源文件：{record.get('file', '')}")
        if record.get("width") and record.get("height"):
            lines.append(f"图片尺寸：{record.get('width')} × {record.get('height')} 像素")
        if status != "成功":
            lines.append(f"状态：{status}")
            message = record.get("error") or record.get("summary") or "未知错误"
            lines.append(f"错误：{message}")
        elif record.get("relative") and output:
            lines.append(f"相对路径：{record.get('relative')}")
        if record.get("elapsed_ms"):
            lines.append(f"耗时：{record.get('elapsed_ms')} ms")
        self._set_detail_text("\n".join(lines))
        can_copy = bool(record.get("text") or record.get("summary"))
        path_exists = any(
            p and Path(p).is_file() for p in (record.get("output"), record.get("file"))
        )
        try:
            self.copy_result_btn.configure(state="normal" if can_copy else "disabled")
            self.open_result_btn.configure(state="normal" if path_exists else "disabled")
        except (tk.TclError, AttributeError):
            pass

    def _copy_selected_result(self) -> None:
        record = self._selected_result_record()
        if not record:
            self.toast("请先选择一条处理结果", kind="warning")
            return
        if record.get("text"):
            value = str(record.get("text"))
            label = "水印载荷" if record.get("output") else "水印文本"
        elif record.get("summary"):
            value = str(record.get("summary"))
            label = "结果摘要"
        else:
            self.toast("当前结果没有可复制内容", kind="warning")
            return
        copy_to_clipboard(self, value)
        self.toast(f"已复制{label}（{len(value)} 字符）", kind="success")

    def _open_selected_file(self) -> None:
        record = self._selected_result_record()
        if not record:
            self.toast("请先选择一条处理结果", kind="warning")
            return
        for candidate in (record.get("output"), record.get("file")):
            if candidate and Path(str(candidate)).is_file():
                open_path_external(Path(str(candidate)))
                self.log(f"打开批量文件：{candidate}")
                return
        self.toast("对应文件不存在或已被移动", kind="warning")

    def _on_result_double_click(self, _event=None):
        record = self._selected_result_record()
        if not record:
            item = self.result_tree.focus()
            if not item:
                return
            values = self.result_tree.item(item, "values")
            if not values:
                return
            name, _status, summary, output = values
            if output and Path(output).exists():
                open_path_external(Path(output))
                return
            if summary:
                copy_to_clipboard(self, str(summary))
                self.toast("已复制结果摘要", kind="info")
                return
        exists = any(
            p and Path(str(p)).is_file() for p in (record.get("output"), record.get("file"))
        )
        if exists:
            self._open_selected_file()
        else:
            self._copy_selected_result()

    def _retry_failed(self):
        targets = [rec for rec in self._results if rec.get("status") in ("失败", "跳过")]
        if not targets:
            self.toast("没有需要重试的失败/跳过项", kind="info")
            return
        if self.app.busy:
            self.toast("已有任务正在运行，请等待完成或取消", kind="warning")
            return
        existing = [rec for rec in targets if Path(rec.get("file", "")).exists()]
        missing = len(targets) - len(existing)
        if not existing:
            self.toast("失败/跳过项对应的源文件均已不存在", kind="warning")
            return
        self._files = [rec["file"] for rec in existing]
        self._rel_paths = {}
        for rec in existing:
            self._rel_paths[rec["file"]] = rec.get("relative") or Path(rec["file"]).name
        self._rebuild_file_tree()
        msg = f"将重试 {len(existing)} 个失败/跳过项"
        if missing:
            msg += f"（{missing} 个源文件已不存在，已忽略）"
        self.toast(msg, kind="info")
        self.log(msg)
        self._start()

    def _open_output_dir(self):
        out = self.output_dir.get().strip() if hasattr(self, "output_dir") else ""
        if not out:
            self.toast("请先选择输出目录", kind="warning")
            return
        path = Path(out).expanduser()
        try:
            path.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            self.toast(f"无法创建输出目录：{exc}", kind="error")
            return
        open_path_external(path)
        self.log(f"打开批量输出目录：{path}")

    def _on_done(self, data: dict):
        self.run_btn.configure(state="normal")
        self.cancel_btn.configure(state="disabled")
        self.progress["value"] = 100
        status_text = "已取消" if data.get("cancelled") else "完成"
        self.progress_var.set(f"{status_text}：已处理 {data.get('completed', 0)}/{data.get('total', 0)} 项")
        self.log(f"批量任务{status_text}：{data.get('completed', 0)}/{data.get('total', 0)}")
        self._refresh_result_view()
        failed = sum(1 for r in self._results if r.get("status") == "失败")
        skipped = sum(1 for r in self._results if r.get("status") == "跳过")
        if data.get("cancelled"):
            self.toast(f"批量任务已取消：已处理 {data.get('completed', 0)}/{data.get('total', 0)} 项", kind="warning")
        elif failed or skipped:
            self.toast(f"批量任务完成：成功 {len(self._results) - failed - skipped} / 失败 {failed} / 跳过 {skipped}",
                       kind="warning", duration=3600)
        else:
            self.toast(f"批量任务完成：全部成功（{len(self._results)} 项）", kind="success")
        self.app.emit("task_finished", "batch", data)

    def _on_error(self, exc: Exception, tb: str):
        self.run_btn.configure(state="normal")
        self.cancel_btn.configure(state="disabled")
        self.progress_var.set(f"批量任务失败：{exc}")
        self.log(f"批量任务失败：{exc}\n{tb}")
        self.toast(f"批量任务失败：{exc}", kind="error")

    # ------------------------------------------------------------------ 导出
    def _reset_export_state(self) -> None:
        self._last_export_path = None
        try:
            self.export_path_var.set("尚未导出")
            self.open_export_btn.configure(state="disabled")
            self.reveal_export_btn.configure(state="disabled")
        except (tk.TclError, AttributeError):
            pass

    def _open_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", kind="warning")
            return
        target = Path(self._last_export_path)
        if not target.is_file():
            self.toast(f"导出文件不存在：{target}", kind="error")
            return
        open_path_external(target)

    def _reveal_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", kind="warning")
            return
        target = Path(self._last_export_path)
        if not target.is_file():
            self.toast(f"导出文件不存在：{target}", kind="error")
            return
        reveal_path_external(target)

    def _export(self, fmt: str):
        if not self._results:
            self.toast("暂无批量结果可导出", kind="warning")
            return
        default = "batch_results." + fmt
        filetypes = [("JSON", "*.json")] if fmt == "json" else [("CSV", "*.csv")]
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("batch_export")
        path = filedialog.asksaveasfilename(parent=self, title=f"导出批量结果 {fmt.upper()}",
                                            initialdir=initial or None,
                                            initialfile=default, defaultextension="." + fmt, filetypes=filetypes)
        if not path:
            return
        try:
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "batch_export")
                self.config.save()
            self._export_to_path(path, fmt)
        except Exception as exc:  # noqa: BLE001
            self.log(f"导出批量结果失败：{exc}")
            self.toast(f"导出失败：{exc}", kind="error")

    def _export_to_path(self, path: str, fmt: str, reveal: bool = True) -> str:
        """把批量结果写入指定 JSON/CSV 文件，并更新界面上的导出文件位置。

        Args:
            path: 目标文件路径。
            fmt: ``json`` 或 ``csv``。
            reveal: 写入成功后是否在系统文件管理器中定位该文件。
        """
        target = Path(path).expanduser().resolve()
        target.parent.mkdir(parents=True, exist_ok=True)
        if fmt == "json":
            target.write_text(json.dumps(self._results, ensure_ascii=False, indent=2), encoding="utf-8")
        else:
            keys = ["file", "name", "relative", "index", "status", "summary", "output", "error",
                    "text", "payload", "algorithm", "algorithm_name", "extended", "confidence",
                    "frame_bits", "block_count", "width", "height", "elapsed_ms"]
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
        self.log(f"批量结果已导出：{target}")
        self.toast(f"已导出：{target.name}", kind="success", duration=3600)
        if reveal:
            reveal_path_external(target)
        return str(target)
