"""生成水印页签：支持默认载体与自定义图片载体、DCT/盲水印/自动算法与代码导出。"""

from __future__ import annotations

import time
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .. import watermark
from ..errors import WatermarkOptions
from .common import (
    BaseTab, ImagePreview, PathPicker, ResultPanel, ScrollableFrame, copy_to_clipboard,
    first_image_path, format_bytes, make_text, parse_float, parse_int, parse_size, q,
    save_image_smart,
)


class GenerateTab(BaseTab):
    title = "生成水印"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme)
        scroll.pack(fill="both", expand=True)
        body = scroll.inner
        body.columnconfigure(0, weight=3)
        body.columnconfigure(1, weight=2)
        body.rowconfigure(0, weight=1)

        left = ttk.Frame(body)
        left.grid(row=0, column=0, sticky="nsew", padx=(0, 14))
        right = ttk.Frame(body)
        right.grid(row=0, column=1, sticky="nsew")

        ttk.Label(left, text="生成带隐藏水印的图片", style="Title.TLabel").pack(anchor="w")
        ttk.Label(left, text="支持标准 DCT、抗攻击盲水印、自动选择，以及把水印嵌入已有图片；所有参数修改后会实时校验。",
                  style="Subtitle.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(2, 12))

        # 载体来源
        src_box = ttk.Labelframe(left, text="载体来源", padding=12)
        src_box.pack(fill="x", pady=(0, 10))
        self.source_mode = tk.StringVar(value="blank")
        row = ttk.Frame(src_box)
        row.pack(fill="x")
        ttk.Radiobutton(row, text="生成默认载体", variable=self.source_mode,
                        value="blank", command=self._sync_source).pack(side="left")
        ttk.Radiobutton(row, text="使用已有图片作为载体", variable=self.source_mode,
                        value="custom", command=self._sync_source).pack(side="left", padx=(16, 0))
        self.carrier_picker = PathPicker(src_box, self.theme, "载体图片",
                                         on_change=self._on_carrier_changed)
        self.carrier_picker.pack(fill="x", pady=(8, 0))

        size_row = ttk.Frame(src_box)
        size_row.pack(fill="x", pady=(8, 0))
        ttk.Label(size_row, text="载体尺寸", width=14).pack(side="left")
        self.size_preset = ttk.Combobox(size_row, state="readonly", width=15,
                                        values=("600 x 600", "800 x 800", "1080 x 1920", "1920 x 1080",
                                                "1200 x 1200", "2000 x 2000", "自定义"))
        self.size_preset.set("600 x 600")
        self.size_preset.pack(side="left", padx=(4, 8))
        self.size_preset.bind("<<ComboboxSelected>>", self._on_preset)
        self.width_var = tk.StringVar(value="600")
        self.height_var = tk.StringVar(value="600")
        self.width_entry = ttk.Entry(size_row, textvariable=self.width_var, width=7)
        self.width_entry.pack(side="left")
        ttk.Label(size_row, text="×").pack(side="left", padx=4)
        self.height_entry = ttk.Entry(size_row, textvariable=self.height_var, width=7)
        self.height_entry.pack(side="left")
        self.width_var.trace_add("write", lambda *_: self._schedule_capacity())
        self.height_var.trace_add("write", lambda *_: self._schedule_capacity())

        # 载荷
        payload_box = ttk.Labelframe(left, text="水印文本 / 元数据", padding=12)
        payload_box.pack(fill="x", pady=(0, 10))
        self.payload_text = make_text(payload_box, self.theme, height=6)
        self.payload_text.pack(fill="x")
        self.payload_text.insert("1.0", "QcoreScanKit-水印")
        self.payload_text.bind("<KeyRelease>", lambda *_: self._schedule_capacity())
        tools = ttk.Frame(payload_box)
        tools.pack(fill="x", pady=(6, 0))
        ttk.Button(tools, text="从文本文件载入…", style="Small.TButton",
                   command=self._load_payload_file).pack(side="left")
        ttk.Button(tools, text="插入示例 JSON", style="Small.TButton",
                   command=self._insert_json).pack(side="left", padx=(6, 0))
        ttk.Button(tools, text="清空", style="Small.TButton",
                   command=self._clear_payload).pack(side="left", padx=(6, 0))
        self.capacity_var = tk.StringVar(value="")
        ttk.Label(payload_box, textvariable=self.capacity_var, style="Muted.TLabel",
                  wraplength=520, justify="left").pack(anchor="w", pady=(6, 0))
        self.payload_status_var = tk.StringVar(value="")
        self.payload_status_label = ttk.Label(payload_box, textvariable=self.payload_status_var,
                                              style="Error.TLabel", wraplength=520, justify="left")
        self.payload_status_label.pack(anchor="w", pady=(3, 0))

        # 算法与参数
        opt_box = ttk.Labelframe(left, text="算法与参数", padding=12)
        opt_box.pack(fill="x", pady=(0, 10))
        grid = ttk.Frame(opt_box)
        grid.pack(fill="x")
        ttk.Label(grid, text="算法").grid(row=0, column=0, sticky="w", pady=4)
        self.algorithm = ttk.Combobox(grid, state="readonly", width=38, values=(
            "自动（按载荷长度选择）",
            "标准 DCT（8×8 中频差分）",
            "抗攻击盲水印（DWT + SVD）",
        ))
        self.algorithm.current(0)
        self.algorithm.grid(row=0, column=1, sticky="w", padx=(8, 0), pady=4)
        self.algorithm.bind("<<ComboboxSelected>>", lambda *_: self._schedule_capacity())
        self.algo_desc_var = tk.StringVar(value="")
        ttk.Label(grid, textvariable=self.algo_desc_var, style="Muted.TLabel",
                  wraplength=480, justify="left").grid(row=1, column=1, sticky="w", padx=(8, 0), pady=(0, 4))
        ttk.Label(grid, text="强度 strength").grid(row=2, column=0, sticky="w", pady=4)
        strength_row = ttk.Frame(grid)
        strength_row.grid(row=2, column=1, sticky="w", padx=(8, 0), pady=4)
        self.strength_var = tk.StringVar(value="24")
        self.strength_slider_var = tk.DoubleVar(value=24.0)
        strength_spin = ttk.Spinbox(strength_row, from_=8, to=64, increment=1,
                                    textvariable=self.strength_var, width=6,
                                    command=self._sync_strength_slider)
        strength_spin.pack(side="left")
        self.strength_scale = ttk.Scale(strength_row, from_=8, to=64,
                                        variable=self.strength_slider_var, length=220,
                                        command=self._on_strength_scale)
        self.strength_scale.pack(side="left", padx=(10, 0))
        self.strength_var.trace_add("write", lambda *_: self._sync_strength_slider())
        ttk.Label(grid, text="（8..64，DCT 默认 24；盲水印映射 d1=strength×1.5）",
                  style="Muted.TLabel").grid(row=3, column=1, sticky="w", padx=(8, 0))
        self.luma_only = tk.BooleanVar(value=False)
        ttk.Checkbutton(grid, text="抗攻击盲水印仅修改亮度通道 Y（lumaOnly）",
                        variable=self.luma_only).grid(row=4, column=1, sticky="w", padx=(8, 0), pady=(4, 0))

        # 输出
        out_box = ttk.Labelframe(left, text="输出", padding=12)
        out_box.pack(fill="x", pady=(0, 10))
        self.output_picker = PathPicker(out_box, self.theme, "保存为",
                                        mode="save",
                                        filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg"), ("所有文件", "*.*")])
        self.output_picker.pack(fill="x")
        self.error_var = tk.StringVar(value="")
        self.error_label = ttk.Label(out_box, textvariable=self.error_var, style="Error.TLabel",
                                     wraplength=520, justify="left")
        self.error_label.pack(anchor="w", pady=(4, 0))
        actions = ttk.Frame(out_box)
        actions.pack(fill="x", pady=(10, 0))
        self.run_btn = ttk.Button(actions, text="生成并保存", style="Accent.TButton", command=self._run_generate)
        self.run_btn.pack(side="left")
        tools_row = ttk.Frame(out_box)
        tools_row.pack(fill="x", pady=(8, 0))
        ttk.Button(tools_row, text="复制 Python 代码", style="Small.TButton", command=self._copy_python).pack(side="left")
        ttk.Button(tools_row, text="复制 CLI 命令", style="Small.TButton", command=self._copy_cli).pack(side="left", padx=(8, 0))
        ttk.Button(tools_row, text="打开输出目录", style="Small.TButton", command=self._open_output_dir).pack(side="left", padx=(8, 0))

        # 右侧预览与结果
        ttk.Label(right, text="生成结果预览", style="Section.TLabel").pack(anchor="w")
        self.preview = ImagePreview(right, self.theme)
        self.preview.pack(fill="x", pady=(6, 10))
        ttk.Label(right, text="执行结果", style="Section.TLabel").pack(anchor="w")
        self.result_panel = ResultPanel(right, self.theme, height=6, show_copy=False,
                                        placeholder="生成完成后，这里显示输出文件路径。")
        self.result_panel.pack(fill="both", expand=True, pady=(6, 0))
        self.result_panel.set_hint("操作步骤：① 选择载体来源  ② 填写水印文本  ③ 选择保存位置  ④ 点击“生成并保存”。")
        self.result_text = self.result_panel.text
        result_actions = ttk.Frame(right)
        result_actions.pack(fill="x", pady=(6, 0))
        ttk.Button(result_actions, text="复制结果摘要", style="Small.TButton",
                   command=self._copy_summary).pack(side="left")
        ttk.Button(result_actions, text="打开输出文件", style="Small.TButton",
                   command=self._open_output_file).pack(side="left", padx=(6, 0))

        self._last_info: dict = {}
        self.primary_action = self._run_generate
        self._apply_config()
        self._sync_source()
        self._update_capacity()

    # ------------------------------------------------------------------ 配置
    def _apply_config(self):
        if self.config is None:
            return
        section = self.config.get("generate", {}) or {}
        try:
            mode = section.get("source_mode", "blank")
            if mode in ("blank", "custom"):
                self.source_mode.set(mode)
            preset = section.get("size_preset", "600 x 600")
            if preset:
                self.size_preset.set(str(preset))
            self.width_var.set(str(section.get("width", "600")))
            self.height_var.set(str(section.get("height", "600")))
            self.strength_var.set(str(section.get("strength", "24")))
            algo = int(section.get("algorithm", 0))
            if 0 <= algo <= 2:
                self.algorithm.current(algo)
            self.luma_only.set(bool(section.get("luma_only", False)))
        except Exception:  # noqa: BLE001
            pass

    def _save_config(self):
        if self.config is None:
            return
        self.config.update_section(
            "generate",
            source_mode=self.source_mode.get(),
            size_preset=self.size_preset.get(),
            width=self.width_var.get(),
            height=self.height_var.get(),
            strength=self.strength_var.get(),
            algorithm=self.algorithm.current(),
            luma_only=bool(self.luma_only.get()),
        )
        self.config.save()

    # ------------------------------------------------------------------ UI 同步
    def _on_strength_scale(self, value):
        try:
            number = float(value)
            text = str(int(round(number))) if abs(number - round(number)) < 0.05 else f"{number:.1f}"
            if self.strength_var.get() != text:
                self.strength_var.set(text)
        except (ValueError, tk.TclError):
            pass

    def _sync_strength_slider(self):
        try:
            value = float(self.strength_var.get())
            if 8.0 <= value <= 64.0:
                self.strength_slider_var.set(value)
        except (ValueError, tk.TclError):
            pass
        self._schedule_capacity()

    def _on_preset(self, _event=None):
        value = self.size_preset.get().replace(" ", "")
        if "x" in value:
            try:
                w, h = parse_size(value)
                self.width_var.set(str(w))
                self.height_var.set(str(h))
            except Exception:  # noqa: BLE001
                pass

    def _sync_source(self):
        custom = self.source_mode.get() == "custom"
        state = "normal" if custom else "disabled"
        for widget in (self.carrier_picker.entry, self.carrier_picker.btn):
            try:
                widget.configure(state=state)
            except tk.TclError:
                pass
        size_state = "disabled" if custom else "normal"
        for widget in (self.size_preset, self.width_entry, self.height_entry):
            try:
                widget.configure(state=size_state if widget is not self.size_preset else ("disabled" if custom else "readonly"))
            except tk.TclError:
                pass
        self._update_capacity()

    def on_drop_paths(self, paths: list[str]) -> bool:
        """拖入图片时自动切换为“已有图片作为载体”并载入预览。"""
        image = first_image_path(paths)
        if not image:
            self.toast("生成页仅支持拖入图片文件；目录请拖到“批量处理”页", kind="warning")
            return False
        self.source_mode.set("custom")
        self._sync_source()
        self.carrier_picker.set(image)
        self.toast(f"已将拖入图片设为载体：{Path(image).name}", kind="success")
        self.log(f"拖入载体图片：{image}")
        return True

    def _on_carrier_changed(self, path: str):
        self._update_capacity()
        if path and Path(path).exists():
            try:
                self.preview.set_image(path)
            except Exception:  # noqa: BLE001
                pass

    def _schedule_capacity(self):
        try:
            self.after_idle(self._update_capacity)
        except tk.TclError:
            pass

    def _current_size(self):
        if self.source_mode.get() == "custom":
            path = self.carrier_picker.get()
            if not path:
                raise ValueError("请选择载体图片")
            with Image.open(path) as img:
                return img.width, img.height
        return parse_int(self.width_var.get(), "宽度"), parse_int(self.height_var.get(), "高度")

    def _payload(self) -> str:
        return self.payload_text.get("1.0", "end-1c")

    def _update_capacity(self):
        try:
            payload = self._payload()
            size = len(payload.encode("utf-8"))
            mode = self.algorithm.current()
            algo_text = {
                0: "自动：按载荷长度选择算法",
                1: "标准 DCT：载荷上限 158 字节，适合短文本",
                2: "抗攻击盲水印：容量更大，适合 JSON/元数据与抗攻击场景",
            }.get(mode, "")
            self.algo_desc_var.set(algo_text)
            if self.source_mode.get() == "custom" and not self.carrier_picker.get():
                self.capacity_var.set(f"当前载荷：{size} 字节（UTF-8）；请选择载体图片查看容量")
                self._refresh_validation()
                return
            w, h = self._current_size()
            ext_max = watermark.extended_max_payload_bytes(w, h)
            rec = watermark.recommended_payload_capacity(w, h)
            dct_max = watermark.MAX_PAYLOAD_BYTES
            self.capacity_var.set(
                f"当前载荷：{size} 字节（UTF-8）   载体：{w}×{h}   "
                f"DCT 最大：{dct_max} 字节   盲水印扩展最大：{ext_max} 字节   推荐容量：{rec} 字节"
            )
            resolved = self._resolved_algorithm(payload) if payload else 0
            if mode == 0 and payload:
                self.algo_desc_var.set(f"{algo_text}；按当前载荷将使用：{'抗攻击盲水印' if resolved == 1 else '标准 DCT'}")
        except Exception as exc:  # noqa: BLE001
            self.capacity_var.set(f"容量信息暂不可用：{exc}")
        finally:
            self._refresh_validation()

    def _refresh_validation(self):
        errors: list[str] = []
        payload = self._payload()
        if not payload:
            errors.append("请输入水印文本或元数据")
        else:
            size = len(payload.encode("utf-8"))
            mode = self.algorithm.current()
            resolved = self._resolved_algorithm(payload)
            if mode == 1 and size > watermark.MAX_PAYLOAD_BYTES:
                errors.append(f"载荷超过标准 DCT 上限：当前 {size} 字节，上限 {watermark.MAX_PAYLOAD_BYTES} 字节；请缩短内容或改用抗攻击盲水印")
            if mode == 2 or (mode == 0 and resolved == 1):
                try:
                    if self.source_mode.get() == "custom" and not self.carrier_picker.get():
                        errors.append("请选择载体图片")
                    else:
                        w, h = self._current_size()
                        ext_max = watermark.extended_max_payload_bytes(w, h)
                        if ext_max > 0 and size > ext_max:
                            errors.append(f"载荷超过当前图片盲水印容量：当前 {size} 字节，上限 {ext_max} 字节；请缩短内容或换用更大图片")
                except Exception:
                    pass
        try:
            strength = float(self.strength_var.get())
            if not (8.0 <= strength <= 64.0):
                errors.append("强度 strength 需在 8..64 之间")
        except ValueError:
            errors.append("强度 strength 必须是数字")
        if self.source_mode.get() == "custom":
            carrier = self.carrier_picker.get()
            if not carrier:
                errors.append("请选择载体图片")
            elif not Path(carrier).exists():
                errors.append("载体图片不存在")
        else:
            try:
                w, h = parse_int(self.width_var.get(), "宽度"), parse_int(self.height_var.get(), "高度")
                if w <= 0 or h <= 0:
                    errors.append("载体尺寸必须大于 0")
            except ValueError as exc:
                errors.append(str(exc))
        message = errors[0] if errors else ""
        self.error_var.set(message)
        if errors:
            self.payload_status_var.set("")
        else:
            self.payload_status_var.set("")
        try:
            self.run_btn.configure(state="normal" if not errors else "disabled")
        except tk.TclError:
            pass
        return not errors

    # ------------------------------------------------------------------ 载荷辅助
    def _load_payload_file(self):
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("text") or None
        path = filedialog.askopenfilename(parent=self, title="选择文本/JSON 文件",
                                          initialdir=initial,
                                          filetypes=[("文本文件", "*.txt *.json"), ("所有文件", "*.*")])
        if not path:
            return
        try:
            text = Path(path).read_text(encoding="utf-8")
            self.payload_text.delete("1.0", "end")
            self.payload_text.insert("1.0", text)
            self._update_capacity()
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "text")
            self.toast("已载入载荷文件", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"读取失败：{exc}")
            self.toast("读取载荷文件失败", kind="error")

    def _insert_json(self):
        sample = ('{"schema":"qcore.watermark","version":1,"traceId":"202612260001",'
                  '"uploadTime":"2026-12-26T12:00:00+08:00","folder":"uploads/2026/12",'
                  '"app":"QcoreScanKitDemo","note":"水印元数据示例"}')
        if self._payload().strip():
            if not messagebox.askyesno("替换确认", "当前载荷不为空，是否替换为示例 JSON？", parent=self):
                return
        self.payload_text.delete("1.0", "end")
        self.payload_text.insert("1.0", sample)
        self._update_capacity()

    def _clear_payload(self):
        self.payload_text.delete("1.0", "end")
        self._update_capacity()

    def _resolved_algorithm(self, payload: str) -> int:
        mode = self.algorithm.current()
        if mode == 0:
            return 1 if len(payload.encode("utf-8")) > watermark.MAX_PAYLOAD_BYTES else 0
        return 1 if mode == 2 else 0

    def _build_options(self, payload: str) -> WatermarkOptions:
        strength = parse_float(self.strength_var.get(), "强度 strength")
        if not (8.0 <= strength <= 64.0):
            raise ValueError("强度 strength 需在 8..64 之间")
        return WatermarkOptions(strength=strength,
                                algorithm=self._resolved_algorithm(payload),
                                luma_only=bool(self.luma_only.get()))

    def _ensure_output_path(self) -> str:
        path = self.output_picker.get()
        if path:
            if not Path(path).suffix:
                path += ".png"
                self.output_picker.set(path)
            return path
        initial = "watermarked.png"
        if self.source_mode.get() == "custom" and self.carrier_picker.get():
            initial = Path(self.carrier_picker.get()).with_name(Path(self.carrier_picker.get()).stem + "_watermarked.png").name
        initialdir = None
        if self.config is not None:
            initialdir = self.config.get("default_output_dir", "") or self.config.recent_dir("save") or None
        path = filedialog.asksaveasfilename(parent=self, title="保存带水印图片", initialfile=initial,
                                            initialdir=initialdir or None,
                                            defaultextension=".png",
                                            filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        if path:
            self.output_picker.set(path)
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "save")
        return path

    # ------------------------------------------------------------------ 生成
    def _run_generate(self):
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", kind="warning")
            return
        if not self._refresh_validation():
            self.toast(self.error_var.get() or "参数不正确", kind="error")
            return
        payload = self._payload()
        try:
            opts = self._build_options(payload)
            output_path = self._ensure_output_path()
            if not output_path:
                return
            if Path(output_path).exists():
                if not messagebox.askyesno("覆盖确认", f"输出文件已存在：\n{output_path}\n是否覆盖？", parent=self):
                    return
            custom = self.source_mode.get() == "custom"
            carrier_path = self.carrier_picker.get() if custom else ""
            width, height = (0, 0) if custom else self._current_size()
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(str(exc))
            self.toast(str(exc), kind="error")
            return
        self._save_config()

        def worker():
            started = time.perf_counter()
            if custom:
                img = Image.open(carrier_path)
                img.load()
                out = watermark.embed_image(img, payload, opts)
                final_w, final_h = out.size
            else:
                out = watermark.create_carrier_image(payload, width, height, opts)
                final_w, final_h = out.size
            saved = save_image_smart(out, output_path)
            return {
                "path": saved,
                "size": (final_w, final_h),
                "algorithm": opts.algorithm,
                "payload_bytes": len(payload.encode("utf-8")),
                "strength": opts.strength,
                "luma_only": opts.luma_only,
                "custom": custom,
                "carrier": carrier_path,
                "elapsed": time.perf_counter() - started,
            }

        self.run_btn.configure(state="disabled")
        self.result_panel.set_status("busy", "正在生成水印…")
        started = self.run_task("生成水印", worker,
                                on_success=self._on_generate_success,
                                on_error=self._on_generate_error,
                                cancelable=False)
        if not started:
            self.run_btn.configure(state="normal")
            self.result_panel.set_status("idle")

    def _on_generate_success(self, info: dict):
        self._last_info = info
        self._refresh_validation()
        self.preview.set_image(info["path"])
        algo_name = "抗攻击盲水印" if info["algorithm"] == 1 else "标准 DCT"
        self.result_panel.set_status("success", "水印生成成功")
        self.result_panel.set_note(f"耗时 {info.get('elapsed', 0):.2f} 秒")
        self.result_panel.set_result(info["path"])
        self.result_panel.set_details([
            ("输出尺寸", f"{info['size'][0]} × {info['size'][1]} 像素"),
            ("水印载荷", f"{info['payload_bytes']} 字节（UTF-8）"),
            ("算法", f"{algo_name}（algorithm={info['algorithm']}）"),
            ("强度 / 亮度", f"strength={info['strength']} · 仅亮度：{'是' if info['luma_only'] else '否'}"),
            ("载体来源", f"已有图片 {info['carrier']}" if info["custom"] else "默认生成载体"),
        ])
        self.result_panel.set_hint("下一步：点击“打开输出文件”查看图片；可到“提取水印”页验证水印是否可恢复。")
        self.reveal_widget(self.result_panel)
        self.log(f"生成水印成功：{info['path']} ({algo_name}, {info['payload_bytes']} 字节, {info.get('elapsed', 0):.2f}s)")
        self.toast("水印生成成功", kind="success")
        self.app.set_current_image(info["path"])
        self.app.emit("result", "generate", info)

    def _on_generate_error(self, exc: Exception, tb: str):
        self._refresh_validation()
        message = getattr(exc, "message", str(exc))
        self.error_var.set(f"生成失败：{message}")
        self.result_panel.set_status("error", "水印生成失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(message)
        self.result_panel.set_details([("错误类型", type(exc).__name__)])
        self.result_panel.set_hint("排查建议：检查输出目录是否有写入权限、载体图片是否可读；若提示容量不足，请增大载体尺寸或缩短水印文本。")
        self.reveal_widget(self.result_panel)
        self.log(f"生成失败：{message}\n{tb}")
        self.toast(f"生成失败：{message}", kind="error")

    def _copy_summary(self):
        text = self.result_panel.summary()
        if not text:
            self.toast("暂无结果可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制结果摘要", kind="success")
        self.log("已复制生成结果摘要到剪贴板")

    def _open_output_file(self):
        path = self._last_info.get("path") or self.output_picker.get()
        if path and Path(path).exists():
            from .common import open_path_external
            open_path_external(Path(path))
        else:
            self.toast("输出文件尚不存在", kind="warning")

    # ------------------------------------------------------------------ 代码导出
    def _python_snippet(self) -> str:
        payload = self._payload()
        try:
            opts = self._build_options(payload)
            out_path = self.output_picker.get() or "watermarked.png"
            if self.source_mode.get() == "custom":
                carrier = self.carrier_picker.get() or "carrier.png"
                return (
                    "from PIL import Image\n"
                    "from qcore_watermark import watermark, WatermarkOptions\n\n"
                    f"payload = {q(payload)}\n"
                    f"opts = WatermarkOptions(strength={opts.strength}, algorithm={opts.algorithm}, "
                    f"luma_only={opts.luma_only})\n"
                    f"carrier = Image.open({q(carrier)})\n"
                    "result = watermark.embed_image(carrier, payload, opts)\n"
                    f"result.save({q(out_path)})\n"
                )
            w, h = self._current_size()
            return (
                "from qcore_watermark import watermark, WatermarkOptions\n\n"
                f"payload = {q(payload)}\n"
                f"opts = WatermarkOptions(strength={opts.strength}, algorithm={opts.algorithm}, "
                f"luma_only={opts.luma_only})\n"
                f"img = watermark.create_carrier_image(payload, {w}, {h}, opts)\n"
                f"img.save({q(out_path)})\n"
            )
        except Exception as exc:  # noqa: BLE001
            return f"# 参数尚不完整：{exc}"

    def _copy_python(self):
        snippet = self._python_snippet()
        copy_to_clipboard(self, snippet)
        self.toast("已复制 Python 代码", kind="success")
        self.log("已复制 Python 代码到剪贴板")

    def _cli_snippet(self) -> str:
        payload = self._payload()
        try:
            opts = self._build_options(payload)
            out_path = self.output_picker.get() or "watermarked.png"
            if self.source_mode.get() == "custom":
                return "# CLI generate 使用默认载体；自定义载体请使用 Python API 或桌面界面"
            w, h = self._current_size()
            algo = "blind" if opts.algorithm == 1 else "dct"
            parts = ["qcore-watermark", "generate", repr(payload), "-o", repr(out_path),
                     "--size", f"{w}x{h}", "--algorithm", algo, "--strength", str(opts.strength)]
            if opts.luma_only:
                parts.append("--luma-only")
            return " ".join(parts)
        except Exception as exc:  # noqa: BLE001
            return f"# 参数尚不完整：{exc}"

    def _copy_cli(self):
        copy_to_clipboard(self, self._cli_snippet())
        self.toast("已复制 CLI 命令", kind="success")
        self.log("已复制 CLI 命令到剪贴板")

    def _open_output_dir(self):
        path = self.output_picker.get()
        if path:
            from .common import open_path_external
            open_path_external(Path(path).parent)
        else:
            self.toast("尚未设置输出路径", kind="warning")

    def focus_primary_path(self) -> bool:
        if self.source_mode.get() == "custom":
            self.carrier_picker.focus_entry()
        else:
            self.output_picker.focus_entry()
        return True
