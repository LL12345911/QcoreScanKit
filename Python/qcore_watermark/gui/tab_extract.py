"""提取水印页签：自动、仅盲水印、仅标准 DCT 三种模式与盲水印高级参数。"""

from __future__ import annotations

import json
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .. import blind, watermark
from .._image import load_image, rotate_quarter_rgba
from ..errors import BlindWatermarkOptions
from .common import (
    BaseTab, ImagePreview, PathPicker, ResultPanel, ScrollableFrame, copy_to_clipboard,
    first_image_path, make_text, parse_float, parse_int, parse_key_values,
)


class ExtractTab(BaseTab):
    title = "提取水印"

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

        ttk.Label(left, text="从图片提取隐藏水印", style="Title.TLabel").pack(anchor="w")
        ttk.Label(left, text="自动模式会先尝试标准 DCT，再回退抗攻击盲水印/扩展自由水印；也可指定单一模式。",
                  style="Subtitle.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(2, 12))

        img_box = ttk.Labelframe(left, text="待检测图片", padding=12)
        img_box.pack(fill="x", pady=(0, 10))
        self.image_picker = PathPicker(img_box, self.theme, "图片路径", on_change=self._on_path_changed)
        self.image_picker.pack(fill="x")
        quick = ttk.Frame(img_box)
        quick.pack(fill="x", pady=(10, 0))
        ttk.Button(quick, text="选择并预览", command=self._choose_image).pack(side="left")
        self.run_btn = ttk.Button(quick, text="提取水印", style="Accent.TButton", command=self._run_extract)
        self.run_btn.pack(side="left", padx=(10, 0))
        quick2 = ttk.Frame(img_box)
        quick2.pack(fill="x", pady=(8, 0))
        ttk.Button(quick2, text="复制提取文本", style="Small.TButton", command=self._copy_result).pack(side="left")
        ttk.Button(quick2, text="复制结果 JSON", style="Small.TButton", command=self._copy_json).pack(side="left", padx=(8, 0))
        ttk.Button(quick2, text="保存结果 JSON…", style="Small.TButton", command=self._save_json).pack(side="left", padx=(8, 0))
        ttk.Button(quick2, text="清空结果", style="Small.TButton", command=self._clear_result).pack(side="left", padx=(8, 0))

        mode_box = ttk.Labelframe(left, text="提取模式", padding=12)
        mode_box.pack(fill="x", pady=(0, 10))
        self.mode = ttk.Combobox(mode_box, state="readonly",
                                 values=("自动（DCT → 盲水印/扩展）", "仅抗攻击盲水印（固定帧）", "仅标准 DCT（含旋转回退）"))
        self.mode.current(0)
        self.mode.pack(anchor="w", fill="x")
        self.mode.bind("<<ComboboxSelected>>", lambda *_: self._save_mode_config())

        self.show_adv = tk.BooleanVar(value=False)
        ttk.Checkbutton(mode_box, text="显示盲水印高级参数", variable=self.show_adv,
                        command=self._toggle_adv).pack(anchor="w", pady=(8, 0))
        self.adv_frame = ttk.Frame(mode_box)
        self._build_adv(self.adv_frame)

        result_box = ttk.Labelframe(left, text="提取结果", padding=12)
        result_box.pack(fill="both", expand=True, pady=(0, 10))
        self.hint_var = tk.StringVar(value="")
        self.result_panel = ResultPanel(result_box, self.theme, height=5, show_copy=False,
                                        hint_var=self.hint_var)
        self.result_panel.pack(fill="both", expand=True)
        self.result_text = self.result_panel.text
        self.result_panel.set_hint("选择图片后点击“提取水印”（快捷键 Cmd/Ctrl + Enter），结果将显示在这里。")
        jump_row = ttk.Frame(result_box)
        jump_row.pack(fill="x", pady=(4, 0))
        ttk.Button(jump_row, text="去几何恢复页", style="Small.TButton",
                   command=lambda: self.app._select_tab("recovery")).pack(side="left")
        ttk.Button(jump_row, text="去攻击模拟页", style="Small.TButton",
                   command=lambda: self.app._select_tab("attack")).pack(side="left", padx=(6, 0))

        ttk.Label(right, text="原图预览", style="Section.TLabel").pack(anchor="w")
        self.preview = ImagePreview(right, self.theme)
        self.preview.pack(fill="x", pady=(6, 10))
        tip = (
            "提示\n"
            "• 自动模式对原图、旋转 90°/180°/270°、常见缩放以及盲水印扩展帧均会自动尝试。\n"
            "• 若图片被裁剪、遮挡或透视变形，请前往“几何恢复”或“攻击模拟”页处理后再提取；\n"
            "  整体缩放或带纯色填充角的小角度旋转，请用“几何恢复”页的“无原图缩放+旋转联合搜索”。\n"
            "• 提取文本可复制，也可保存为 JSON 便于审计。\n"
            "• 快捷键：Cmd/Ctrl+Enter 执行提取，Cmd/Ctrl+L 聚焦图片路径。"
        )
        ttk.Label(right, text=tip, style="Muted.TLabel", justify="left", wraplength=265).pack(anchor="w")

        self._last_result = None
        self._last_info: dict = {}
        if self.config is not None:
            try:
                mode = int((self.config.get("extract", {}) or {}).get("mode", 0))
                if 0 <= mode <= 2:
                    self.mode.current(mode)
            except Exception:  # noqa: BLE001
                pass
        self.primary_action = self._run_extract
        self._toggle_adv()

    def _build_adv(self, parent):
        fields = ttk.Frame(parent)
        fields.pack(fill="x", pady=(6, 0))
        self.adv_vars = {
            "d1": tk.StringVar(value="36"),
            "d2": tk.StringVar(value="20"),
            "password_image": tk.StringVar(value="1"),
            "password_watermark": tk.StringVar(value="1"),
        }
        defs = [("d1", "d1（8..128）"), ("d2", "d2（0..64）"),
                ("password_image", "passwordImage"), ("password_watermark", "passwordWatermark")]
        for row, (key, label) in enumerate(defs):
            ttk.Label(fields, text=label, width=20).grid(row=row, column=0, sticky="w", pady=2)
            ttk.Entry(fields, textvariable=self.adv_vars[key], width=12).grid(row=row, column=1, sticky="w", pady=2)
        checks = ttk.Frame(parent)
        checks.pack(fill="x", pady=(4, 0))
        self.adv_flags = {
            "fast_mode": tk.BooleanVar(value=False),
            "luma_only": tk.BooleanVar(value=False),
            "adaptive_strength": tk.BooleanVar(value=False),
        }
        labels = {"fast_mode": "fastMode 快速模式", "luma_only": "lumaOnly 仅亮度",
                  "adaptive_strength": "adaptiveStrength 自适应强度"}
        for key, var in self.adv_flags.items():
            ttk.Checkbutton(checks, text=labels[key], variable=var).pack(side="left", padx=(0, 14))

    def _toggle_adv(self):
        if self.show_adv.get():
            self.adv_frame.pack(fill="x")
        else:
            self.adv_frame.pack_forget()

    def _save_mode_config(self):
        if self.config is not None:
            self.config.update_section("extract", mode=self.mode.current())
            self.config.save()

    # ------------------------------------------------------------------ 图片
    def on_drop_paths(self, paths: list[str]) -> bool:
        """拖入图片时填入待检测路径并加载预览。"""
        image = first_image_path(paths)
        if not image:
            self.toast("提取页仅支持拖入图片文件；目录请拖到“批量处理”页", kind="warning")
            return False
        self.image_picker.set(image)
        self._load_preview(image, from_user=True)
        self.toast(f"已载入拖入图片：{Path(image).name}", kind="success")
        self.log(f"拖入待检测图片：{image}")
        return True

    def _choose_image(self):
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("image") or None
        path = filedialog.askopenfilename(
            parent=self, title="选择待检测图片", initialdir=initial or None,
            filetypes=[("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.heic"), ("所有文件", "*.*")])
        if path:
            self.image_picker.set(path)
            self._load_preview(path, from_user=True)
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "image")

    def _on_path_changed(self, path: str):
        if not path:
            self.image_picker.clear_error()
            return
        candidate = Path(path).expanduser()
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            return
        if not candidate.is_file():
            self.image_picker.set_error("路径不是文件")
            return
        self.image_picker.clear_error()
        self._load_preview(path, from_user=False)

    def _load_preview(self, path: str, from_user: bool):
        if not path or not Path(path).exists():
            return
        try:
            self.preview.set_image(path)
            if from_user:
                self.app.set_current_image(path)
            self.app.emit("image_loaded", path)
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片无法打开：{exc}")

    def on_current_image_changed(self, path: str):
        try:
            if Path(path).exists() and self.image_picker.get() != path:
                self.image_picker.set(path)
        except Exception:  # noqa: BLE001
            pass

    # ------------------------------------------------------------------ 参数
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

    # ------------------------------------------------------------------ 提取
    def _run_extract(self):
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", kind="warning")
            return
        path = self.image_picker.get()
        if not path:
            self.image_picker.set_error("请先选择一张图片")
            self.toast("请先选择一张图片", kind="warning")
            return
        if not Path(path).exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self.toast("图片不存在", kind="error")
            return
        self.image_picker.clear_error()
        mode = self.mode.current()
        try:
            blind_opts = self._blind_options()
        except Exception as exc:  # noqa: BLE001
            self.hint_var.set(str(exc))
            self.toast(str(exc), kind="error")
            return
        self._save_mode_config()
        self.hint_var.set("")
        self.run_btn.configure(state="disabled")

        def worker():
            img = Image.open(path)
            img.load()
            if mode == 0:
                result = watermark.extract(img, error_on_failure=True)
                if result is None:
                    raise RuntimeError("未检测到有效水印")
                return {"mode": "auto", "result": result, "blind": False}
            if mode == 1:
                res = blind.extract(img, blind_opts)
                if res is None:
                    raise RuntimeError("未检测到固定帧盲水印")
                return {"mode": "blind", "result": res, "blind": True}
            # 仅标准 DCT：原图 + 四方向旋转回退
            rgba = load_image(img)
            for turns in range(4):
                candidate = rotate_quarter_rgba(rgba, turns) if turns else rgba
                text, conf, blocks = watermark._decode_dct_pixels(candidate)  # noqa: SLF001
                if text:
                    from ..errors import WatermarkResult
                    result = WatermarkResult(text=text, confidence=conf, block_count=blocks,
                                             algorithm=0, frame_bits=0, extended=False)
                    return {"mode": "dct", "result": result, "blind": False}
            raise RuntimeError("未检测到标准 DCT 水印")

        self.result_panel.set_status("busy", "正在提取水印…")
        started = self.run_task("提取水印", worker, on_success=self._on_success,
                                on_error=self._on_error, cancelable=False)
        if not started:
            self.run_btn.configure(state="normal")
            self.result_panel.set_status("idle")

    def _on_success(self, data: dict):
        self.run_btn.configure(state="normal")
        result = data["result"]
        self._last_result = data
        self._last_info = {}
        if data["blind"]:
            text = result.text or ""
            meta = [
                ("识别模式", "仅抗攻击盲水印（固定帧）"),
                ("置信度", f"{result.confidence:.4f}（valid={result.valid}）"),
                ("帧信息", f"frame_bits={result.frame_bits} · block_count={result.block_count}"),
                ("载荷", f"{len(result.payload_data)} 字节 · hex {result.payload_data.hex()}"),
                ("文本长度", f"{len(text.encode('utf-8'))} 字节（UTF-8）"),
            ]
            self._last_info = result.json_dict()
        else:
            text = result.text or ""
            algo = "抗攻击盲水印/扩展" if result.algorithm == 1 else "标准 DCT"
            meta = [
                ("识别模式", "自动（DCT → 盲水印/扩展）" if data["mode"] == "auto" else "仅标准 DCT"),
                ("算法", f"{algo}（algorithm={result.algorithm}）"),
                ("置信度", f"{result.confidence:.4f}（valid={result.valid}）"),
                ("帧信息", f"frame_bits={result.frame_bits} · block_count={result.block_count} · 扩展帧：{'是' if result.extended else '否'}"),
                ("文本长度", f"{len(text.encode('utf-8'))} 字节（UTF-8）"),
            ]
            self._last_info = result.json_dict()
        self.result_panel.set_status("success", "水印提取成功")
        self.result_panel.set_note("")
        self.result_panel.set_result(text, "（提取成功，但文本为空）")
        self._set_meta(meta)
        self.result_panel.set_hint("下一步：可复制提取文本，或“保存结果 JSON”用于审计。")
        self.reveal_widget(self.result_panel)
        self.log(f"提取成功：{len(text.encode('utf-8'))} 字节，来源模式={data['mode']}")
        self.toast("提取成功", kind="success")
        self.app.emit("result", "extract", data)

    def _on_error(self, exc: Exception, tb: str):
        self.run_btn.configure(state="normal")
        code = getattr(exc, "code", None)
        msg = getattr(exc, "message", str(exc))
        self.result_panel.set_status("error", "水印提取失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(msg)
        self._set_meta([("错误类型", type(exc).__name__), ("错误码", str(code) if code is not None else "无")])
        self.result_panel.set_hint("排查建议：确认图片为含水印的原图；若图片被裁剪、透视变形，或被整体缩放/带纯色填充角的小角度旋转，"
                                   "请先到“几何恢复”页对应模式处理后再提取。")
        self.reveal_widget(self.result_panel)
        self.log(f"提取失败：{msg}\n{tb}")
        self.toast(f"提取失败：{msg}", kind="error")

    def _set_meta(self, meta) -> None:
        """设置技术明细；支持 (字段, 值) 列表或旧的整段文本。"""
        pairs = meta if isinstance(meta, (list, tuple)) else parse_key_values(str(meta))
        self.result_panel.set_details(pairs)

    def _copy_result(self):
        text = self.result_text.get("1.0", "end-1c").strip()
        if not text:
            self.toast("暂无提取结果可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制提取文本", kind="success")
        self.log("已复制提取文本到剪贴板")

    def _copy_json(self):
        if not self._last_result:
            self.toast("暂无提取结果可复制", kind="warning")
            return
        payload = {"source": self.image_picker.get(), "mode": self._last_result["mode"],
                   "result": self._last_info}
        copy_to_clipboard(self, json.dumps(payload, ensure_ascii=False, indent=2))
        self.toast("已复制结果 JSON", kind="success")
        self.log("已复制提取结果 JSON 到剪贴板")

    def _clear_result(self):
        self._last_result = None
        self._last_info = {}
        self.result_text.delete("1.0", "end")
        self._set_meta("")
        self.hint_var.set("")
        self.toast("已清空提取结果")

    def _save_json(self):
        if not self._last_result:
            self.toast("尚无提取结果", kind="warning")
            return
        initialdir = None
        if self.config is not None:
            initialdir = self.config.recent_dir("save") or None
        path = filedialog.asksaveasfilename(parent=self, title="保存提取结果 JSON",
                                            initialdir=initialdir or None,
                                            initialfile="extract_result.json",
                                            defaultextension=".json", filetypes=[("JSON", "*.json")])
        if not path:
            return
        payload = {"source": self.image_picker.get(), "mode": self._last_result["mode"],
                   "result": self._last_info}
        try:
            Path(path).write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "save")
            self.toast("提取结果已保存", kind="success")
            self.log(f"提取结果已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            self.hint_var.set(f"保存失败：{exc}")
            self.toast("保存提取结果失败", kind="error")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True
