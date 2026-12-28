"""盲水印与自由水印页签：固定帧盲水印、自由字符串/比特流/水印图片嵌入与提取。"""

from __future__ import annotations

from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

import numpy as np
from PIL import Image

from .. import blind
from ..errors import BlindWatermarkOptions
from .common import (
    BaseTab, ImagePreview, PathPicker, ScrollableFrame, copy_to_clipboard,
    first_image_path, make_text, parse_float, parse_int, save_image_smart,
)


class BlindTab(BaseTab):
    title = "盲水印 / 自由水印"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme)
        scroll.pack(fill="both", expand=True)
        body = scroll.inner
        body.columnconfigure(0, weight=3)
        body.columnconfigure(1, weight=2)
        left = ttk.Frame(body)
        left.grid(row=0, column=0, sticky="nsew", padx=(0, 14))
        right = ttk.Frame(body)
        right.grid(row=0, column=1, sticky="nsew")

        ttk.Label(left, text="抗攻击盲水印与自由水印", style="Title.TLabel").pack(anchor="w")
        ttk.Label(left, text="固定帧盲水印使用 256/512-bit 帧（最多 58 字节）；自由水印可嵌入任意文本、比特流或整张灰度图片。",
                  style="Subtitle.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(2, 10))

        self.show_adv = tk.BooleanVar(value=False)
        ttk.Checkbutton(left, text="显示盲水印高级参数（d1 / d2 / 密码 / 快速模式 / 仅亮度 / 自适应强度）",
                        variable=self.show_adv, command=self._toggle_adv).pack(anchor="w")
        self.adv_holder = ttk.Frame(left)
        self.adv_holder.pack(fill="x")
        self._build_adv(self.adv_holder)
        self._toggle_adv()

        self.notebook = ttk.Notebook(left)
        self.notebook.pack(fill="both", expand=True, pady=(10, 0))
        self.fixed_tab = ttk.Frame(self.notebook, padding=10)
        self.free_tab = ttk.Frame(self.notebook, padding=10)
        self.notebook.add(self.fixed_tab, text="固定帧盲水印")
        self.notebook.add(self.free_tab, text="自由水印")
        self._build_fixed(self.fixed_tab)
        self._build_free(self.free_tab)

        ttk.Label(right, text="结果预览", style="Section.TLabel").pack(anchor="w")
        self.preview = ImagePreview(right, self.theme)
        self.preview.pack(fill="x", pady=(6, 10))
        ttk.Label(right, text="任务信息", style="Section.TLabel").pack(anchor="w")
        self.info_text = make_text(right, self.theme, height=14)
        self.info_text.pack(fill="both", expand=True, pady=(6, 0))

        self._last_free_image = None
        self._fixed_img = ImagePreview(self.fixed_tab, self.theme, max_size=(180, 120))
        self.after_idle(self._stabilize_free_mode_height)

    def _stabilize_free_mode_height(self):
        """固定自由水印三种输入模式的容器高度，切换模式时页面不上下抖动。"""
        try:
            self.update_idletasks()
            heights = [frame.winfo_reqheight() for frame in
                       (self.free_raw_frame, self.free_bits_frame, self.free_image_frame)]
            if heights:
                self.free_mode_holder.configure(height=max(heights))
                self.free_mode_holder.pack_propagate(False)
        except tk.TclError:
            pass

    def on_drop_paths(self, paths: list[str]) -> bool:
        """拖入图片时按当前 Notebook 页签设为固定帧/自由水印的已有图片载体并预览。"""
        image = first_image_path(paths)
        if not image:
            self.toast("盲水印页仅支持拖入图片文件；目录请拖到“批量处理”页", kind="warning")
            return False
        try:
            current = self.notebook.index(self.notebook.select())
        except tk.TclError:
            current = 0
        if current == 0:
            self.fixed_source.set("custom")
            self._sync_fixed_source()
            self.fixed_carrier.set(image)
        else:
            self.free_source.set("custom")
            self._sync_free_source()
            self.free_carrier.set(image)
        try:
            self.preview.set_image(image)
        except Exception:  # noqa: BLE001
            pass
        self.toast(f"已载入拖入图片：{Path(image).name}", kind="success")
        self.log(f"拖入盲水印图片：{image}")
        return True

    # ------------------------------------------------------------------ 通用高级参数
    def _build_adv(self, parent):
        box = ttk.Labelframe(parent, text="盲水印高级参数（所有操作共享）", padding=8)
        box.pack(fill="x", pady=(6, 0))
        grid = ttk.Frame(box)
        grid.pack(fill="x")
        self.adv_vars = {
            "d1": tk.StringVar(value="36"),
            "d2": tk.StringVar(value="20"),
            "password_image": tk.StringVar(value="1"),
            "password_watermark": tk.StringVar(value="1"),
        }
        defs = [("d1", "d1 强度（8..128）"), ("d2", "d2 余量（0..64）"),
                ("password_image", "passwordImage"), ("password_watermark", "passwordWatermark")]
        for i, (key, label) in enumerate(defs):
            row, col = divmod(i, 2)
            ttk.Label(grid, text=label).grid(row=row, column=col * 2, sticky="w", padx=(0, 6), pady=3)
            ttk.Entry(grid, textvariable=self.adv_vars[key], width=8).grid(
                row=row, column=col * 2 + 1, sticky="w", padx=(0, 18), pady=3)
        self.adv_flags = {
            "fast_mode": tk.BooleanVar(value=False),
            "luma_only": tk.BooleanVar(value=False),
            "adaptive_strength": tk.BooleanVar(value=False),
        }
        flags = ttk.Frame(box)
        flags.pack(fill="x", pady=(4, 0))
        names = {"fast_mode": "fastMode", "luma_only": "lumaOnly", "adaptive_strength": "adaptiveStrength"}
        for key, var in self.adv_flags.items():
            ttk.Checkbutton(flags, text=names[key], variable=var).pack(side="left", padx=(0, 16))

    def _toggle_adv(self):
        if self.show_adv.get():
            self.adv_holder.pack(fill="x")
        else:
            # 隐藏内部内容但保留 holder 的 pack 管理，避免 pack order 异常
            for child in self.adv_holder.winfo_children():
                child.pack_forget()
        if self.show_adv.get():
            for child in self.adv_holder.winfo_children():
                child.pack(fill="x")

    def _blind_options(self) -> BlindWatermarkOptions:
        d1 = parse_float(self.adv_vars["d1"].get(), "d1")
        d2 = parse_float(self.adv_vars["d2"].get(), "d2")
        if not (8.0 <= d1 <= 128.0):
            raise ValueError("d1 需在 8..128 之间")
        if not (0.0 <= d2 <= 64.0):
            raise ValueError("d2 需在 0..64 之间")
        return BlindWatermarkOptions(
            d1=d1, d2=d2,
            password_image=parse_int(self.adv_vars["password_image"].get(), "passwordImage"),
            password_watermark=parse_int(self.adv_vars["password_watermark"].get(), "passwordWatermark"),
            fast_mode=bool(self.adv_flags["fast_mode"].get()),
            luma_only=bool(self.adv_flags["luma_only"].get()),
            adaptive_strength=bool(self.adv_flags["adaptive_strength"].get()),
        )

    # ------------------------------------------------------------------ 固定帧 UI
    def _build_fixed(self, parent):
        src = ttk.Labelframe(parent, text="载体与载荷", padding=10)
        src.pack(fill="x", pady=(0, 8))
        self.fixed_source = tk.StringVar(value="blank")
        row = ttk.Frame(src)
        row.pack(fill="x")
        ttk.Radiobutton(row, text="默认空白载体（无可见图案底图）", variable=self.fixed_source,
                        value="blank", command=self._sync_fixed_source).pack(side="left")
        ttk.Radiobutton(row, text="已有图片", variable=self.fixed_source,
                        value="custom", command=self._sync_fixed_source).pack(side="left", padx=(14, 0))
        size_row = ttk.Frame(src)
        size_row.pack(fill="x", pady=(6, 0))
        ttk.Label(size_row, text="载体尺寸").pack(side="left")
        self.fixed_w = tk.StringVar(value="600")
        self.fixed_h = tk.StringVar(value="600")
        self.fixed_w_entry = ttk.Entry(size_row, textvariable=self.fixed_w, width=7)
        self.fixed_w_entry.pack(side="left", padx=(6, 3))
        ttk.Label(size_row, text="×").pack(side="left")
        self.fixed_h_entry = ttk.Entry(size_row, textvariable=self.fixed_h, width=7)
        self.fixed_h_entry.pack(side="left", padx=(3, 0))
        ttk.Label(src, text="尺寸要求：至少 128×128（256-bit）或约 184×184（512-bit）",
                  style="Muted.TLabel", wraplength=480, justify="left").pack(anchor="w", pady=(4, 0))
        self.fixed_carrier = PathPicker(src, self.theme, "已有图片", on_change=lambda *_: self._schedule_capacity())
        self.fixed_carrier.pack(fill="x", pady=(6, 0))
        ttk.Label(src, text="载荷文本（UTF-8，最多 58 字节）").pack(anchor="w", pady=(8, 2))
        self.fixed_payload = make_text(src, self.theme, height=3)
        self.fixed_payload.pack(fill="x")
        self.fixed_payload.insert("1.0", "QcoreScanKit-固定帧盲水印")
        self.fixed_payload.bind("<KeyRelease>", lambda *_: self._schedule_capacity())
        self.fixed_capacity_var = tk.StringVar(value="")
        ttk.Label(src, textvariable=self.fixed_capacity_var, style="Muted.TLabel").pack(anchor="w", pady=(4, 0))

        for var in (self.fixed_w, self.fixed_h):
            var.trace_add("write", lambda *_: self._schedule_capacity())

        out = ttk.Labelframe(parent, text="生成并保存", padding=10)
        out.pack(fill="x", pady=(0, 8))
        self.fixed_output = PathPicker(out, self.theme, "保存为", mode="save",
                                       filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        self.fixed_output.pack(fill="x")
        btns = ttk.Frame(out)
        btns.pack(fill="x", pady=(8, 0))
        ttk.Button(btns, text="生成固定帧盲水印", style="Accent.TButton",
                   command=self._run_fixed_generate).pack(side="left")
        ttk.Button(btns, text="打开输出目录", command=lambda: self._open_dir(self.fixed_output.get())).pack(
            side="left", padx=(8, 0))

        ext = ttk.Labelframe(parent, text="提取固定帧盲水印", padding=10)
        ext.pack(fill="x")
        self.fixed_extract_picker = PathPicker(ext, self.theme, "图片路径", on_change=self._on_fixed_extract_path)
        self.fixed_extract_picker.pack(fill="x")
        row = ttk.Frame(ext)
        row.pack(fill="x", pady=(8, 0))
        ttk.Button(row, text="提取固定帧盲水印", style="Accent.TButton",
                   command=self._run_fixed_extract).pack(side="left")
        ttk.Button(row, text="复制结果", command=lambda: self._copy_text(self.fixed_result)).pack(
            side="left", padx=(8, 0))
        self.fixed_result = make_text(ext, self.theme, height=4)
        self.fixed_result.pack(fill="x", pady=(8, 0))
        self._sync_fixed_source()

    def _sync_fixed_source(self):
        custom = self.fixed_source.get() == "custom"
        state = "disabled" if custom else "normal"
        for widget in (self.fixed_w_entry, self.fixed_h_entry):
            widget.configure(state=state)
        for widget in (self.fixed_carrier.entry, self.fixed_carrier.btn):
            widget.configure(state="normal" if custom else "disabled")
        self._schedule_capacity()

    def _on_fixed_extract_path(self, path: str):
        if path and Path(path).exists():
            try:
                self.preview.set_image(path)
            except Exception:  # noqa: BLE001
                pass

    # ------------------------------------------------------------------ 自由水印 UI
    def _build_free(self, parent):
        src = ttk.Labelframe(parent, text="载体", padding=10)
        src.pack(fill="x", pady=(0, 8))
        self.free_source = tk.StringVar(value="blank")
        row = ttk.Frame(src)
        row.pack(fill="x")
        ttk.Radiobutton(row, text="默认空白载体", variable=self.free_source,
                        value="blank", command=self._sync_free_source).pack(side="left")
        ttk.Radiobutton(row, text="已有图片", variable=self.free_source,
                        value="custom", command=self._sync_free_source).pack(side="left", padx=(14, 0))
        size_row = ttk.Frame(src)
        size_row.pack(fill="x", pady=(6, 0))
        ttk.Label(size_row, text="载体尺寸").pack(side="left")
        self.free_w = tk.StringVar(value="600")
        self.free_h = tk.StringVar(value="600")
        self.free_w_entry = ttk.Entry(size_row, textvariable=self.free_w, width=7)
        self.free_w_entry.pack(side="left", padx=(6, 3))
        ttk.Label(size_row, text="×").pack(side="left")
        self.free_h_entry = ttk.Entry(size_row, textvariable=self.free_h, width=7)
        self.free_h_entry.pack(side="left", padx=(3, 10))
        self.free_carrier = PathPicker(src, self.theme, "已有图片", on_change=lambda *_: self._schedule_capacity())
        self.free_carrier.pack(fill="x", pady=(6, 0))
        self.free_capacity_var = tk.StringVar(value="")
        ttk.Label(src, textvariable=self.free_capacity_var, style="Muted.TLabel").pack(anchor="w", pady=(4, 0))
        for var in (self.free_w, self.free_h):
            var.trace_add("write", lambda *_: self._schedule_capacity())

        payload_box = ttk.Labelframe(parent, text="要嵌入的自由水印", padding=10)
        payload_box.pack(fill="x", pady=(0, 8))
        self.free_mode = tk.StringVar(value="raw")
        mode_row = ttk.Frame(payload_box)
        mode_row.pack(fill="x")
        for value, text in (("raw", "原始字符串（UTF-8）"), ("bits", "比特流（0/1）"),
                            ("image", "水印图片（整张灰度图）")):
            ttk.Radiobutton(mode_row, text=text, variable=self.free_mode, value=value,
                            command=self._switch_free_mode).pack(side="left", padx=(0, 14))
        self.free_mode_holder = ttk.Frame(payload_box)
        self.free_mode_holder.pack(fill="x", pady=(6, 0))

        self.free_raw_frame = ttk.Frame(self.free_mode_holder)
        ttk.Label(self.free_raw_frame, text="自由水印文本").pack(anchor="w")
        self.free_raw_text = make_text(self.free_raw_frame, self.theme, height=3)
        self.free_raw_text.pack(fill="x")
        self.free_raw_text.insert("1.0", "QcoreScanKit-FreeWatermark")
        self.free_raw_text.bind("<KeyRelease>", lambda *_: self._schedule_capacity())
        self.free_raw_bits_var = tk.StringVar(value="")
        ttk.Label(self.free_raw_frame, textvariable=self.free_raw_bits_var, style="Muted.TLabel").pack(anchor="w", pady=(3, 0))

        self.free_bits_frame = ttk.Frame(self.free_mode_holder)
        ttk.Label(self.free_bits_frame, text="比特流（仅 0/1，可含空格换行）").pack(anchor="w")
        self.free_bits_text = make_text(self.free_bits_frame, self.theme, height=3)
        self.free_bits_text.pack(fill="x")
        self.free_bits_text.insert("1.0", "101100111000111100001010")
        self.free_bits_text.bind("<KeyRelease>", lambda *_: self._schedule_capacity())
        self.free_bits_count_var = tk.StringVar(value="")
        ttk.Label(self.free_bits_frame, textvariable=self.free_bits_count_var, style="Muted.TLabel").pack(anchor="w", pady=(3, 0))

        self.free_image_frame = ttk.Frame(self.free_mode_holder)
        self.free_wm_picker = PathPicker(self.free_image_frame, self.theme, "水印图片",
                                         on_change=lambda *_: self._schedule_capacity())
        self.free_wm_picker.pack(fill="x")
        self.free_image_info_var = tk.StringVar(value="水印图片会按灰度>128 转为 0/1 比特并嵌入其全部像素位")
        ttk.Label(self.free_image_frame, textvariable=self.free_image_info_var,
                  style="Muted.TLabel").pack(anchor="w", pady=(3, 0))

        out = ttk.Labelframe(parent, text="生成并保存", padding=10)
        out.pack(fill="x", pady=(0, 8))
        self.free_output = PathPicker(out, self.theme, "保存为", mode="save",
                                      filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        self.free_output.pack(fill="x")
        btns = ttk.Frame(out)
        btns.pack(fill="x", pady=(8, 0))
        ttk.Button(btns, text="生成自由水印图片", style="Accent.TButton",
                   command=self._run_free_generate).pack(side="left")
        ttk.Button(btns, text="打开输出目录", command=lambda: self._open_dir(self.free_output.get())).pack(
            side="left", padx=(8, 0))

        ext = ttk.Labelframe(parent, text="提取自由水印", padding=10)
        ext.pack(fill="x")
        self.free_extract_picker = PathPicker(ext, self.theme, "图片路径", on_change=self._on_free_extract_path)
        self.free_extract_picker.pack(fill="x")
        params = ttk.Frame(ext)
        params.pack(fill="x", pady=(6, 0))
        self.free_extract_raw_bits = tk.StringVar(value="")
        self.free_extract_bits_count = tk.StringVar(value="")
        self.free_extract_w = tk.StringVar(value="")
        self.free_extract_h = tk.StringVar(value="")
        ttk.Label(params, text="文本 bitCount").grid(row=0, column=0, sticky="w")
        ttk.Entry(params, textvariable=self.free_extract_raw_bits, width=8).grid(row=0, column=1, sticky="w", padx=(4, 14))
        ttk.Label(params, text="比特流 bitCount").grid(row=0, column=2, sticky="w")
        ttk.Entry(params, textvariable=self.free_extract_bits_count, width=8).grid(row=0, column=3, sticky="w", padx=(4, 14))
        ttk.Label(params, text="水印图 宽").grid(row=1, column=0, sticky="w", pady=(4, 0))
        ttk.Entry(params, textvariable=self.free_extract_w, width=8).grid(row=1, column=1, sticky="w", padx=(4, 14), pady=(4, 0))
        ttk.Label(params, text="水印图 高").grid(row=1, column=2, sticky="w", pady=(4, 0))
        ttk.Entry(params, textvariable=self.free_extract_h, width=8).grid(row=1, column=3, sticky="w", padx=(4, 14), pady=(4, 0))
        ttk.Label(ext, text="提取参数会自动使用上方嵌入模式；也可手动填写。文本/比特流模式读取对应 bitCount，水印图片模式读取宽×高。",
                  style="Muted.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(4, 0))
        btns = ttk.Frame(ext)
        btns.pack(fill="x", pady=(8, 0))
        ttk.Button(btns, text="提取自由水印", style="Accent.TButton",
                   command=self._run_free_extract).pack(side="left")
        ttk.Button(btns, text="复制结果", command=lambda: self._copy_text(self.free_result)).pack(
            side="left", padx=(8, 0))
        ttk.Button(btns, text="保存提取的水印图片…", command=self._save_free_extracted_image).pack(
            side="left", padx=(8, 0))
        self.free_result = make_text(ext, self.theme, height=4)
        self.free_result.pack(fill="x", pady=(8, 0))
        self._switch_free_mode()
        self._sync_free_source()

    def _sync_free_source(self):
        custom = self.free_source.get() == "custom"
        state = "disabled" if custom else "normal"
        for widget in (self.free_w_entry, self.free_h_entry):
            widget.configure(state=state)
        for widget in (self.free_carrier.entry, self.free_carrier.btn):
            widget.configure(state="normal" if custom else "disabled")
        self._schedule_capacity()

    def _switch_free_mode(self):
        for frame in (self.free_raw_frame, self.free_bits_frame, self.free_image_frame):
            frame.pack_forget()
        mode = self.free_mode.get()
        if mode == "raw":
            self.free_raw_frame.pack(fill="x")
        elif mode == "bits":
            self.free_bits_frame.pack(fill="x")
        else:
            self.free_image_frame.pack(fill="x")
        self._update_free_info_vars()
        self._schedule_capacity()

    def _parsed_free_bits(self) -> np.ndarray:
        text = self.free_bits_text.get("1.0", "end-1c")
        cleaned = "".join(ch for ch in text if ch in "01")
        if not cleaned:
            raise ValueError("比特流不能为空，且只能包含 0 和 1")
        if any(ch not in "01 \t\r\n" for ch in text):
            raise ValueError("比特流只能包含 0、1 和空白字符")
        return np.frombuffer(bytes(int(ch) for ch in cleaned), dtype=np.uint8)

    def _free_carrier_size(self) -> tuple[int, int]:
        if self.free_source.get() == "custom":
            path = self.free_carrier.get()
            if not path:
                raise ValueError("请选择已有图片")
            with Image.open(path) as img:
                return img.width, img.height
        return parse_int(self.free_w.get(), "宽度"), parse_int(self.free_h.get(), "高度")

    def _free_capacity_bits(self, w: int, h: int) -> int:
        return max(blind._block_count_for_size(w, h) - 1, 0)  # noqa: SLF001

    def _update_free_info_vars(self):
        raw = self.free_raw_text.get("1.0", "end-1c") if hasattr(self, "free_raw_text") else ""
        count = blind.raw_string_bit_count(raw) if raw else 0
        self.free_raw_bits_var.set(f"UTF-8 比特数：{count}（提取时填入该 bitCount）" if raw else "")
        try:
            bits = self._parsed_free_bits()
            self.free_bits_count_var.set(f"比特数：{len(bits)}")
        except Exception as exc:  # noqa: BLE001
            self.free_bits_count_var.set(f"比特流无效：{exc}")
        wm_path = self.free_wm_picker.get()
        if wm_path and Path(wm_path).exists():
            try:
                with Image.open(wm_path) as img:
                    self.free_image_info_var.set(
                        f"水印图片 {img.width} × {img.height}，共 {img.width * img.height} 比特（按灰度 >128 二值化）")
            except Exception as exc:  # noqa: BLE001
                self.free_image_info_var.set(f"水印图片无法读取：{exc}")
        else:
            self.free_image_info_var.set("水印图片会按灰度>128 转为 0/1 比特并嵌入其全部像素位")

    # ------------------------------------------------------------------ 容量刷新
    def _schedule_capacity(self):
        try:
            self.after_idle(self._update_capacity)
        except tk.TclError:
            pass

    def _update_capacity(self):
        try:
            self._update_free_info_vars()
        except Exception:  # noqa: BLE001
            pass
        # 固定帧容量
        try:
            if self.fixed_source.get() == "custom":
                path = self.fixed_carrier.get()
                if path and Path(path).exists():
                    with Image.open(path) as img:
                        fw, fh = img.width, img.height
                else:
                    fw = fh = 0
            else:
                fw, fh = parse_int(self.fixed_w.get(), "宽度"), parse_int(self.fixed_h.get(), "高度")
            if fw > 0 and fh > 0:
                blocks = blind._block_count_for_size(fw, fh)  # noqa: SLF001
                payload = self.fixed_payload.get("1.0", "end-1c")
                nbytes = len(payload.encode("utf-8"))
                if nbytes <= blind.BLIND_LEGACY_PAYLOAD_BYTES:
                    need_bits = blind.BLIND_LEGACY_FRAME_BITS
                else:
                    need_bits = blind.BLIND_FRAME_BITS
                ok = blocks >= need_bits
                self.fixed_capacity_var.set(
                    f"载荷 {nbytes} 字节（上限 {blind.BLIND_PAYLOAD_BYTES}）   载体 {fw}×{fh}："
                    f"分块数 {blocks}，需要 {need_bits} 块（{'满足' if ok else '不足，请放大尺寸'}）"
                )
            else:
                self.fixed_capacity_var.set("请填写尺寸或选择有效载体图片")
        except Exception as exc:  # noqa: BLE001
            self.fixed_capacity_var.set(f"固定帧容量信息不可用：{exc}")

        # 自由水印容量
        try:
            if self.free_source.get() == "custom":
                path = self.free_carrier.get()
                if path and Path(path).exists():
                    with Image.open(path) as img:
                        w, h = img.width, img.height
                else:
                    w = h = 0
            else:
                w, h = parse_int(self.free_w.get(), "宽度"), parse_int(self.free_h.get(), "高度")
            if w > 0 and h > 0:
                max_bits = self._free_capacity_bits(w, h)
                self.free_capacity_var.set(
                    f"载体 {w}×{h}：自由水印最大可嵌入 {max_bits} 比特（约 {max_bits // 8} 字节）"
                )
            else:
                self.free_capacity_var.set("请填写尺寸或选择有效载体图片")
        except Exception as exc:  # noqa: BLE001
            self.free_capacity_var.set(f"自由水印容量信息不可用：{exc}")

    # ------------------------------------------------------------------ 固定帧操作
    def _ensure_output(self, picker: PathPicker, initial: str) -> str:
        path = picker.get()
        if path:
            if not Path(path).suffix:
                path += ".png"
                picker.set(path)
            return path
        path = filedialog.asksaveasfilename(parent=self, title="保存水印图片", initialfile=initial,
                                            defaultextension=".png",
                                            filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        if path:
            picker.set(path)
        return path

    def _run_fixed_generate(self):
        payload = self.fixed_payload.get("1.0", "end-1c")
        if not payload:
            messagebox.showwarning("提示", "请输入固定帧载荷", parent=self)
            return
        data = payload.encode("utf-8")
        if len(data) > blind.BLIND_PAYLOAD_BYTES:
            messagebox.showerror("载荷过长", f"固定帧最多 {blind.BLIND_PAYLOAD_BYTES} 字节，当前 {len(data)} 字节", parent=self)
            return
        try:
            opts = self._blind_options()
            out_path = self._ensure_output(self.fixed_output, "blind_fixed.png")
            if not out_path:
                return
            custom = self.fixed_source.get() == "custom"
            carrier_path = self.fixed_carrier.get() if custom else ""
            w = parse_int(self.fixed_w.get(), "宽度")
            h = parse_int(self.fixed_h.get(), "高度")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("参数错误", str(exc), parent=self)
            return

        def worker():
            if custom:
                carrier = Image.open(carrier_path)
                carrier.load()
                out = blind.embed_image(carrier, payload, opts)
            else:
                out = blind.create_carrier_image(payload, w, h, opts)
            saved = save_image_smart(out, out_path)
            return {"path": saved, "size": out.size, "payload_bytes": len(data)}

        self.run_task("生成固定帧盲水印", worker, on_success=self._on_fixed_generated,
                      on_error=lambda exc, tb: self.log(tb))

    def _on_fixed_generated(self, info: dict):
        self.preview.set_image(info["path"])
        self.fixed_extract_picker.set(info["path"])
        self.fixed_result.delete("1.0", "end")
        self._write_info(
            f"固定帧盲水印生成成功\n输出：{info['path']}\n尺寸：{info['size'][0]} × {info['size'][1]}\n"
            f"载荷：{info['payload_bytes']} 字节"
        )
        self.log(f"固定帧盲水印已生成：{info['path']}")
        self.app.set_current_image(info["path"])

    def _run_fixed_extract(self):
        path = self.fixed_extract_picker.get()
        if not path or not Path(path).exists():
            messagebox.showwarning("提示", "请选择要提取的图片路径", parent=self)
            return
        try:
            opts = self._blind_options()
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("参数错误", str(exc), parent=self)
            return

        def worker():
            img = Image.open(path)
            img.load()
            res = blind.extract(img, opts)
            if res is None:
                raise RuntimeError("未检测到固定帧盲水印")
            return res

        self.run_task("提取固定帧盲水印", worker, on_success=self._on_fixed_extracted,
                      on_error=lambda exc, tb: self._fixed_extract_failed(exc, tb))

    def _on_fixed_extracted(self, res):
        text = res.text or ""
        self.fixed_result.delete("1.0", "end")
        self.fixed_result.insert("1.0", text)
        self.preview.set_image(self.fixed_extract_picker.get())
        self._write_info(
            f"固定帧盲水印提取成功\n文本：{text}\nvalid={res.valid} confidence={res.confidence:.4f}\n"
            f"block_count={res.block_count} frame_bits={res.frame_bits}\n"
            f"payload 字节数={len(res.payload_data)}\npayload hex={res.payload_data.hex()}"
        )
        self.log(f"固定帧盲水印提取成功：{text}")
        self.app.emit("result", "blind_fixed_extract", res.json_dict())

    def _fixed_extract_failed(self, exc: Exception, tb: str):
        self.fixed_result.delete("1.0", "end")
        msg = getattr(exc, "message", str(exc))
        self.fixed_result.insert("1.0", f"提取失败：{msg}")
        self._write_info(f"固定帧盲水印提取失败：{msg}")
        self.log(f"固定帧盲水印提取失败：{msg}\n{tb}")

    # ------------------------------------------------------------------ 自由水印操作
    def _on_free_extract_path(self, path: str):
        if path and Path(path).exists():
            try:
                self.preview.set_image(path)
            except Exception:  # noqa: BLE001
                pass

    def _run_free_generate(self):
        mode = self.free_mode.get()
        try:
            opts = self._blind_options()
            out_path = self._ensure_output(self.free_output, "blind_free.png")
            if not out_path:
                return
            raw_text = ""
            bits = None
            wm_path = ""
            wm_size = (0, 0)
            if mode == "raw":
                raw_text = self.free_raw_text.get("1.0", "end-1c")
                if not raw_text:
                    raise ValueError("自由水印文本不能为空")
            elif mode == "bits":
                bits = self._parsed_free_bits()
            else:
                wm_path = self.free_wm_picker.get()
                if not wm_path or not Path(wm_path).exists():
                    raise ValueError("请选择水印图片")
                with Image.open(wm_path) as wm:
                    wm_size = (wm.width, wm.height)
            custom = self.free_source.get() == "custom"
            carrier_path = self.free_carrier.get() if custom else ""
            w = parse_int(self.free_w.get(), "宽度")
            h = parse_int(self.free_h.get(), "高度")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("参数错误", str(exc), parent=self)
            return

        def worker():
            if custom:
                carrier = Image.open(carrier_path)
                carrier.load()
            else:
                carrier = blind.create_blank_carrier_image(w, h)
            if mode == "raw":
                out = blind.embed_raw_string(carrier, raw_text, opts)
                bit_count = blind.raw_string_bit_count(raw_text)
                extracted_text = raw_text
            elif mode == "bits":
                out = blind.embed_bits(carrier, bits, opts)
                bit_count = int(len(bits))
                extracted_text = None
            else:
                wm_img = Image.open(wm_path)
                wm_img.load()
                out = blind.embed_watermark_image(carrier, wm_img, opts)
                bit_count = int(wm_size[0] * wm_size[1])
                extracted_text = None
            saved = save_image_smart(out, out_path)
            return {"path": saved, "size": out.size, "mode": mode, "bit_count": bit_count,
                    "raw_text": extracted_text, "wm_size": wm_size}

        self.run_task("生成自由水印", worker, on_success=self._on_free_generated,
                      on_error=lambda exc, tb: self.log(tb))

    def _on_free_generated(self, info: dict):
        self.preview.set_image(info["path"])
        self.free_extract_picker.set(info["path"])
        mode = info["mode"]
        if mode == "raw":
            self.free_extract_raw_bits.set(str(info["bit_count"]))
        elif mode == "bits":
            self.free_extract_bits_count.set(str(info["bit_count"]))
        else:
            self.free_extract_w.set(str(info["wm_size"][0]))
            self.free_extract_h.set(str(info["wm_size"][1]))
        self.free_result.delete("1.0", "end")
        mode_name = {"raw": "原始字符串", "bits": "比特流", "image": "水印图片"}[mode]
        self._write_info(
            f"自由水印生成成功（{mode_name}）\n输出：{info['path']}\n尺寸：{info['size'][0]} × {info['size'][1]}\n"
            f"嵌入比特数：{info['bit_count']}\n提取参数已自动填入下方"
        )
        self.log(f"自由水印已生成（{mode_name}，{info['bit_count']} 比特）：{info['path']}")
        self.app.set_current_image(info["path"])

    def _run_free_extract(self):
        path = self.free_extract_picker.get()
        if not path or not Path(path).exists():
            messagebox.showwarning("提示", "请选择要提取的图片路径", parent=self)
            return
        try:
            opts = self._blind_options()
            mode = self.free_mode.get()
            raw_bits = i_bits = iw = ih = 0
            if mode == "raw":
                raw_bits = parse_int(self.free_extract_raw_bits.get(), "文本 bitCount")
                if raw_bits <= 0:
                    raise ValueError("文本 bitCount 必须大于 0")
            elif mode == "bits":
                i_bits = parse_int(self.free_extract_bits_count.get(), "比特流 bitCount")
                if i_bits <= 0:
                    raise ValueError("比特流 bitCount 必须大于 0")
            else:
                iw = parse_int(self.free_extract_w.get(), "水印图宽度")
                ih = parse_int(self.free_extract_h.get(), "水印图高度")
                if iw <= 0 or ih <= 0:
                    raise ValueError("水印图片宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("参数错误", str(exc), parent=self)
            return

        def worker():
            img = Image.open(path)
            img.load()
            if mode == "raw":
                res = blind.extract_raw_result(img, raw_bits, opts)
                return {"mode": "raw", "raw": res}
            if mode == "bits":
                res = blind.extract_raw_result(img, i_bits, opts)
                return {"mode": "bits", "raw": res}
            wm = blind.extract_watermark_image(img, iw, ih, opts)
            return {"mode": "image", "image": wm}

        self.run_task("提取自由水印", worker, on_success=self._on_free_extracted,
                      on_error=lambda exc, tb: self._free_extract_failed(exc, tb))

    def _on_free_extracted(self, data: dict):
        self.preview.set_image(self.free_extract_picker.get())
        if data["mode"] == "image":
            wm = data["image"]
            self._last_free_image = wm
            self.free_result.delete("1.0", "end")
            self.free_result.insert("1.0", f"已提取水印图片：{wm.width} × {wm.height}（灰度图），可点击“保存提取的水印图片…”保存")
            self._write_info(f"自由水印提取成功（水印图片模式）\n尺寸：{wm.width} × {wm.height}\n可保存为图片查看")
            self.log(f"自由水印图片提取成功：{wm.width}×{wm.height}")
            return
        res = data["raw"]
        if data["mode"] == "raw":
            text = res.text
            if text is None:
                raise RuntimeError("提取到的比特流不是合法 UTF-8 文本")
            display = text
        else:
            display = "".join("1" if (int(b) & 1) else "0" for b in res.bits)
        self.free_result.delete("1.0", "end")
        self.free_result.insert("1.0", display)
        self._write_info(
            f"自由水印提取成功（{'原始字符串' if data['mode'] == 'raw' else '比特流'}）\n"
            f"bit_count={res.bit_count}\nblock_count={res.block_count}\nconfidence={res.confidence:.4f}\n"
            f"结果字节数：{len(display.encode('utf-8'))}"
        )
        self.log(f"自由水印提取成功：{res.bit_count} 比特")
        self.app.emit("result", "blind_free_extract", res.json_dict())

    def _free_extract_failed(self, exc: Exception, tb: str):
        self.free_result.delete("1.0", "end")
        msg = getattr(exc, "message", str(exc))
        self.free_result.insert("1.0", f"提取失败：{msg}")
        self._write_info(f"自由水印提取失败：{msg}")
        self.log(f"自由水印提取失败：{msg}\n{tb}")

    def _save_free_extracted_image(self):
        if self._last_free_image is None:
            messagebox.showinfo("提示", "尚无可保存的提取水印图片，请先在水印图片模式执行提取", parent=self)
            return
        path = filedialog.asksaveasfilename(parent=self, title="保存提取的水印图片", initialfile="extracted_watermark.png",
                                            defaultextension=".png", filetypes=[("PNG 图片", "*.png")])
        if not path:
            return
        try:
            save_image_smart(self._last_free_image, path)
            self.log(f"提取的水印图片已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("保存失败", str(exc), parent=self)

    # ------------------------------------------------------------------ 小工具
    def _write_info(self, text: str):
        self.info_text.delete("1.0", "end")
        self.info_text.insert("1.0", text)

    def _copy_text(self, widget: tk.Text):
        text = widget.get("1.0", "end-1c")
        if text:
            copy_to_clipboard(self, text)
            self.log("已复制到剪贴板")

    def _open_dir(self, path: str):
        if path:
            from .common import open_path_external
            open_path_external(Path(path).parent)
        else:
            messagebox.showinfo("提示", "尚未设置输出路径", parent=self)