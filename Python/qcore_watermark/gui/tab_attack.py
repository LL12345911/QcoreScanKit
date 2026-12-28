"""攻击模拟页签：对图片施加各类攻击并输出预览，可选自动提取验证水印存活情况。"""

from __future__ import annotations

from typing import Optional

import json
import time
from datetime import datetime
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .. import attack, watermark
from .common import (
    BaseTab, ImagePreview, PathPicker, ResultPanel, ScrollableFrame, copy_to_clipboard,
    first_image_path, make_text, open_path_external, parse_float, parse_int, save_image_smart,
)

ATTACK_SPECS = {
    "crop（归一化裁剪）": ("crop", [
        ("x", "x", "0.1"), ("y", "y", "0.1"), ("w", "w", "0.8"), ("h", "h", "0.8"),
        ("scale", "输出缩放", "1.0"),
    ]),
    "crop_pixels（像素裁剪）": ("crop_pixels", [
        ("x", "x（像素）", "40"), ("y", "y（像素）", "40"), ("w", "宽（像素）", "240"),
        ("h", "高（像素）", "240"), ("scale", "输出缩放", "1.0"),
    ]),
    "resize（缩放）": ("resize", [("width", "目标宽", "800"), ("height", "目标高", "600")]),
    "bright（亮度变化）": ("bright", [("ratio", "亮度倍率", "1.1")]),
    "shelter（随机遮挡）": ("shelter", [
        ("ratio", "遮挡比例", "0.15"), ("count", "遮挡块数", "3"), ("seed", "随机种子", "0")]),
    "salt_pepper（椒盐噪声）": ("salt_pepper", [("ratio", "噪声比例", "0.02"), ("seed", "随机种子", "0")]),
    "rotate（旋转）": ("rotate", [("angle", "旋转角度（度）", "15")]),
    "rotate_resize（旋转+缩放）": ("rotate_resize", [
        ("angle", "旋转角度（度）", "2"), ("width", "目标宽", "576"), ("height", "目标高", "768")]),
    "cut_height（上下裁切）": ("cut_height", [("ratio", "裁切比例", "0.1")]),
    "cut_width（左右裁切）": ("cut_width", [("ratio", "裁切比例", "0.1")]),
    "cut_screenshot（截图裁剪）": ("cut_screenshot", [
        ("x", "x", "0.0"), ("y", "y", "0.0"), ("w", "w", "1.0"), ("h", "h", "1.0"), ("scale", "缩放", "1.0")]),
    "pad_to_size（补边到指定尺寸）": ("pad_to_size", [("width", "目标宽", "1200"), ("height", "目标高", "1200")]),
    "tile_to_size（平铺到指定尺寸）": ("tile_to_size", [("width", "目标宽", "1200"), ("height", "目标高", "1200")]),
}


class AttackTab(BaseTab):
    title = "攻击模拟"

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

        ttk.Label(left, text="攻击模拟与鲁棒性验证", style="Title.TLabel").pack(anchor="w")
        ttk.Label(left, text="对当前图片模拟裁剪、缩放、亮度、遮挡、噪声、旋转、截图、补边、平铺等攻击，"
                             "并可立即提取水印确认是否存活。",
                  style="Subtitle.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(2, 10))

        img_box = ttk.Labelframe(left, text="输入图片", padding=10)
        img_box.pack(fill="x", pady=(0, 10))
        self.image_picker = PathPicker(img_box, self.theme, "图片路径", on_change=self._on_image_changed)
        self.image_picker.pack(fill="x")

        cfg = ttk.Labelframe(left, text="攻击类型与参数", padding=10)
        cfg.pack(fill="x", pady=(0, 10))
        top_row = ttk.Frame(cfg)
        top_row.pack(fill="x")
        self.attack_choice = ttk.Combobox(top_row, state="readonly", values=list(ATTACK_SPECS.keys()))
        self.attack_choice.current(0)
        self.attack_choice.pack(side="left", fill="x", expand=True)
        self.attack_choice.bind("<<ComboboxSelected>>", lambda *_: self._on_attack_changed())
        ttk.Label(top_row, text="强度预设").pack(side="left", padx=(10, 4))
        self.preset_choice = ttk.Combobox(top_row, state="readonly", width=9,
                                          values=("自定义", "轻度", "中度", "重度"))
        self.preset_choice.current(0)
        self.preset_choice.pack(side="left")
        self.preset_choice.bind("<<ComboboxSelected>>", lambda *_: self._apply_preset())
        self.params_holder = ttk.Frame(cfg)
        self.params_holder.pack(fill="x", pady=(8, 0))
        self.param_frames: dict[str, ttk.Frame] = {}
        self.param_vars: dict[str, dict[str, tk.StringVar]] = {}
        for label, (key, specs) in ATTACK_SPECS.items():
            frame = ttk.Frame(self.params_holder)
            self.param_frames[key] = frame
            self.param_vars[key] = {}
            for i, (pname, plabel, default) in enumerate(specs):
                row, col = divmod(i, 2)
                ttk.Label(frame, text=plabel).grid(row=row, column=col * 2, sticky="w", padx=(0, 4), pady=3)
                var = tk.StringVar(value=default)
                self.param_vars[key][pname] = var
                ttk.Entry(frame, textvariable=var, width=9).grid(
                    row=row, column=col * 2 + 1, sticky="w", padx=(0, 20), pady=3)

        out = ttk.Labelframe(left, text="输出与验证", padding=10)
        out.pack(fill="x", pady=(0, 10))
        self.output_picker = PathPicker(out, self.theme, "保存为", mode="save",
                                        filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        self.output_picker.pack(fill="x")
        opts_row = ttk.Frame(out)
        opts_row.pack(fill="x", pady=(6, 0))
        self.auto_extract = tk.BooleanVar(value=True)
        ttk.Checkbutton(opts_row, text="攻击后自动提取水印验证", variable=self.auto_extract).pack(side="left")
        self.jpeg_quality = tk.StringVar(value="0.9")
        ttk.Label(opts_row, text="JPEG 质量").pack(side="left", padx=(16, 4))
        ttk.Entry(opts_row, textvariable=self.jpeg_quality, width=6).pack(side="left")
        actions = ttk.Frame(out)
        actions.pack(fill="x", pady=(10, 0))
        self.run_btn = ttk.Button(actions, text="执行攻击并预览", style="Accent.TButton",
                                  command=self._run_attack)
        self.run_btn.pack(side="left")
        tools_row = ttk.Frame(out)
        tools_row.pack(fill="x", pady=(8, 0))
        ttk.Button(tools_row, text="复制结果信息", style="Small.TButton", command=self._copy_info).pack(side="left")
        ttk.Button(tools_row, text="复制结果 JSON", style="Small.TButton", command=self._copy_json).pack(side="left", padx=(8, 0))
        ttk.Button(tools_row, text="打开输出文件", style="Small.TButton", command=self._open_output_file).pack(side="left", padx=(8, 0))
        self.error_var = tk.StringVar(value="")
        self.error_label = ttk.Label(out, textvariable=self.error_var, style="Error.TLabel",
                                     wraplength=520, justify="left")
        self.error_label.pack(anchor="w", pady=(4, 0))

        ttk.Label(right, text="攻击结果预览", style="Section.TLabel").pack(anchor="w")
        self.preview = ImagePreview(right, self.theme)
        self.preview.pack(fill="x", pady=(6, 10))
        ttk.Label(right, text="攻击结果", style="Section.TLabel").pack(anchor="w")
        self.result_panel = ResultPanel(right, self.theme, height=5, show_copy=False)
        self.result_panel.pack(fill="both", expand=True, pady=(6, 0))
        self.info_text = self.result_panel.text
        self.result_panel.set_hint("选择图片与攻击类型后点击“开始攻击模拟”，这里将显示输出文件与水印验证结果。")

        # 历史记录表格（跨两列）
        history_box = ttk.Labelframe(body, text="攻击历史记录", padding=10)
        history_box.grid(row=1, column=0, columnspan=2, sticky="nsew", pady=(12, 0))
        h_tools = ttk.Frame(history_box)
        h_tools.pack(fill="x", pady=(0, 6))
        self.only_failed_history = tk.BooleanVar(value=False)
        ttk.Checkbutton(h_tools, text="只看失败/异常", variable=self.only_failed_history,
                        command=self._refresh_history_view).pack(side="left")
        ttk.Button(h_tools, text="导出历史 JSON…", style="Small.TButton",
                   command=self._export_history).pack(side="left", padx=(8, 0))
        ttk.Button(h_tools, text="清空历史", style="Small.TButton",
                   command=self._clear_history).pack(side="left", padx=(6, 0))
        self.history_count_var = tk.StringVar(value="暂无攻击记录")
        ttk.Label(h_tools, textvariable=self.history_count_var, style="Muted.TLabel").pack(side="right")
        h_wrap = ttk.Frame(history_box)
        h_wrap.pack(fill="both", expand=True)
        self.history_tree = ttk.Treeview(h_wrap, columns=("time", "type", "status", "text", "output"),
                                         show="headings", height=4)
        for col, text, width, stretch in (
            ("time", "时间", 70, False), ("type", "攻击 / 参数", 160, False),
            ("status", "验证状态", 80, False), ("text", "提取文本 / 错误", 210, True),
            ("output", "输出文件", 210, True),
        ):
            self.history_tree.heading(col, text=text)
            self.history_tree.column(col, width=width, stretch=stretch)
        ysb = ttk.Scrollbar(h_wrap, orient="vertical", command=self.history_tree.yview)
        xsb = ttk.Scrollbar(h_wrap, orient="horizontal", command=self.history_tree.xview)
        self.history_tree.configure(yscrollcommand=ysb.set, xscrollcommand=xsb.set)
        self.history_tree.grid(row=0, column=0, sticky="nsew")
        ysb.grid(row=0, column=1, sticky="ns")
        xsb.grid(row=1, column=0, sticky="ew")
        h_wrap.rowconfigure(0, weight=1)
        h_wrap.columnconfigure(0, weight=1)
        self.history_tree.bind("<Double-1>", self._on_history_double_click)

        self._history: list[dict] = []
        self._last_info: dict = {}
        self.original_image = None
        self.primary_action = self._run_attack
        if self.config is not None:
            section = self.config.get("attack", {}) or {}
            if section.get("jpeg_quality"):
                self.jpeg_quality.set(str(section.get("jpeg_quality")))
            self.auto_extract.set(bool(section.get("auto_extract", True)))
        self._show_params()
        self.after_idle(self._stabilize_param_height)

    def _stabilize_param_height(self):
        """把所有攻击类型的参数区固定为最高一项的高度，切换类型时页面不跳动。"""
        try:
            self.update_idletasks()
            heights = [frame.winfo_reqheight() for frame in self.param_frames.values()]
            if heights:
                self.params_holder.configure(height=max(heights))
                self.params_holder.pack_propagate(False)
        except tk.TclError:
            pass

    def on_drop_paths(self, paths: list[str]) -> bool:
        """拖入图片时填入输入图片并载入预览。"""
        image = first_image_path(paths)
        if not image:
            self.toast("攻击模拟页仅支持拖入图片文件；目录请拖到“批量处理”页", kind="warning")
            return False
        self.image_picker.set(image)
        self.toast(f"已载入拖入图片：{Path(image).name}", kind="success")
        self.log(f"拖入待攻击图片：{image}")
        return True

    def _show_params(self):
        for frame in self.param_frames.values():
            frame.pack_forget()
        key = ATTACK_SPECS[self.attack_choice.get()][0]
        self.param_frames[key].pack(fill="x")

    def _on_attack_changed(self):
        self.preset_choice.current(0)
        self._show_params()

    def _apply_preset(self):
        name = self.preset_choice.get()
        if name == "自定义":
            return
        key = ATTACK_SPECS[self.attack_choice.get()][0]
        vars_map = self.param_vars[key]
        light, medium, heavy = {"轻度": 0, "中度": 1, "重度": 2}[name], None, None
        idx = {"轻度": 0, "中度": 1, "重度": 2}[name]
        def setv(param, values):
            if param in vars_map:
                vars_map[param].set(str(values[idx]))
        if key == "rotate":
            setv("angle", [5, 15, 30])
        elif key == "rotate_resize":
            setv("angle", [2, 5, 10])
            setv("width", [576, 480, 384])
            setv("height", [768, 640, 512])
        elif key in ("crop", "cut_screenshot"):
            r = [0.03, 0.08, 0.15][idx]
            setv("x", [r, r, r]); setv("y", [r, r, r])
            setv("w", [1 - 2 * r] * 3); setv("h", [1 - 2 * r] * 3)
        elif key == "crop_pixels":
            r = [20, 40, 80][idx]
            setv("x", [r] * 3); setv("y", [r] * 3)
            setv("w", [280, 240, 160]); setv("h", [280, 240, 160])
        elif key in ("cut_height", "cut_width"):
            setv("ratio", [0.05, 0.1, 0.2])
        elif key == "bright":
            setv("ratio", [1.03, 1.08, 1.15])
        elif key == "shelter":
            setv("ratio", [0.05, 0.12, 0.2]); setv("count", [1, 3, 5])
        elif key == "salt_pepper":
            setv("ratio", [0.005, 0.02, 0.05])
        elif key == "resize":
            setv("width", [720, 600, 400]); setv("height", [540, 450, 300])
        elif key in ("pad_to_size", "tile_to_size"):
            setv("width", [800, 1000, 1200]); setv("height", [800, 1000, 1200])
        self.error_var.set("")
        self.log(f"已应用攻击参数预设：{name}（{self.attack_choice.get()}）")

    def _on_image_changed(self, path: str):
        if not path:
            return
        candidate = Path(path)
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            return
        try:
            self.preview.set_image(path)
            self.original_image = Image.open(path)
            self.original_image.load()
            self.image_picker.clear_error()
            self.error_var.set("")
            if not self.output_picker.get():
                stem = Path(path).stem
                self.output_picker.set(str(Path(path).with_name(f"{stem}_attacked.png")))
            self._write_info(f"已载入图片：{path}\n尺寸：{self.original_image.width} × {self.original_image.height}",
                             status="idle", title="图片已载入")
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片读取失败：{exc}")
            self._write_info(f"图片读取失败：{exc}", status="error", title="图片读取失败")

    def on_current_image_changed(self, path: str):
        if Path(path).exists() and self.image_picker.get() != path:
            self.image_picker.set(path)

    def _params(self, key: str) -> dict:
        raw = {k: v.get().strip() for k, v in self.param_vars[key].items()}
        if key in ("resize", "pad_to_size", "tile_to_size"):
            return {"width": parse_int(raw["width"], "宽度"), "height": parse_int(raw["height"], "高度")}
        if key == "crop":
            return {"normalized_rect": (parse_float(raw["x"], "x"), parse_float(raw["y"], "y"),
                                        parse_float(raw["w"], "w"), parse_float(raw["h"], "h")),
                    "scale": parse_float(raw["scale"], "scale")}
        if key == "crop_pixels":
            return {"pixel_rect": (parse_int(raw["x"], "x"), parse_int(raw["y"], "y"),
                                   parse_int(raw["w"], "w"), parse_int(raw["h"], "h")),
                    "scale": parse_float(raw["scale"], "scale")}
        if key == "cut_screenshot":
            return {"normalized_rect": (parse_float(raw["x"], "x"), parse_float(raw["y"], "y"),
                                        parse_float(raw["w"], "w"), parse_float(raw["h"], "h")),
                    "scale": parse_float(raw["scale"], "scale")}
        if key == "bright":
            return {"ratio": parse_float(raw["ratio"], "ratio")}
        if key == "shelter":
            return {"ratio": parse_float(raw["ratio"], "ratio"), "count": parse_int(raw["count"], "count"),
                    "seed": parse_int(raw["seed"], "seed")}
        if key == "salt_pepper":
            return {"ratio": parse_float(raw["ratio"], "ratio"), "seed": parse_int(raw["seed"], "seed")}
        if key == "rotate":
            return {"angle_degrees": parse_float(raw["angle"], "角度")}
        if key == "rotate_resize":
            return {"angle_degrees": parse_float(raw["angle"], "角度"),
                    "width": parse_int(raw["width"], "宽度"), "height": parse_int(raw["height"], "高度")}
        if key in ("cut_height", "cut_width"):
            return {"ratio": parse_float(raw["ratio"], "ratio")}
        raise ValueError(f"未实现的攻击类型：{key}")

    def _run_attack(self):
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", kind="warning")
            return
        self.error_var.set("")
        src = self.image_picker.get()
        if not src or not Path(src).exists():
            self.image_picker.set_error("请先选择输入图片")
            self.error_var.set("请先选择输入图片")
            self.toast("请先选择输入图片", kind="warning")
            return
        label = self.attack_choice.get()
        key = ATTACK_SPECS[label][0]
        try:
            params = self._params(key)
            output = self.output_picker.get()
            if not output:
                initialdir = None
                if self.config is not None:
                    initialdir = self.config.get("default_output_dir", "") or self.config.recent_dir("save") or None
                output = filedialog.asksaveasfilename(parent=self, title="保存攻击结果",
                                                      initialdir=initialdir or None,
                                                      initialfile=f"attacked_{key}.png",
                                                      defaultextension=".png",
                                                      filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
                if not output:
                    return
                self.output_picker.set(output)
            elif Path(output).exists():
                if not messagebox.askyesno("覆盖确认", f"输出文件已存在：\n{output}\n是否覆盖？", parent=self):
                    return
            jpeg_quality = parse_float(self.jpeg_quality.get(), "JPEG 质量")
            if not (0.1 <= jpeg_quality <= 1.0):
                raise ValueError("JPEG 质量需在 0.1..1.0，例如 0.9")
            verify = bool(self.auto_extract.get())
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return
        if self.config is not None:
            self.config.update_section("attack", jpeg_quality=self.jpeg_quality.get(),
                                       auto_extract=verify)
            self.config.save()

        def worker():
            started = time.perf_counter()
            extra = {}
            if key == "rotate":
                result_image = attack.rotate(src, params["angle_degrees"])
            elif key == "rotate_resize":
                rotated = attack.rotate(src, params["angle_degrees"])
                result_image = attack.resize(rotated, params["width"], params["height"])
            elif key == "shelter":
                result_image = attack.shelter(src, params["ratio"], params["count"], params["seed"])
            elif key == "salt_pepper":
                result_image = attack.salt_pepper(src, params["ratio"], params["seed"])
            elif key == "bright":
                result_image = attack.bright(src, params["ratio"])
            elif key == "resize":
                result_image = attack.resize(src, params["width"], params["height"])
            elif key == "crop":
                result_image = attack.crop(src, params["normalized_rect"], params["scale"])
            elif key == "crop_pixels":
                result_image = attack.crop_pixels(src, params["pixel_rect"], params["scale"])
            elif key == "cut_height":
                result_image = attack.cut_height(src, params["ratio"])
            elif key == "cut_width":
                result_image = attack.cut_width(src, params["ratio"])
            elif key == "cut_screenshot":
                result_image = attack.cut_screenshot(src, params["normalized_rect"], params["scale"])
            elif key == "pad_to_size":
                result_image = attack.pad_to_size(src, params["width"], params["height"])
            elif key == "tile_to_size":
                result_image = attack.tile_to_size(src, params["width"], params["height"])
            else:
                raise ValueError(key)
            saved = save_image_smart(result_image, output, quality=jpeg_quality)
            verify_info = None
            if verify:
                try:
                    res = watermark.extract(saved, error_on_failure=False)
                    verify_info = res.json_dict() if res is not None else None
                except Exception as exc:  # noqa: BLE001
                    verify_info = {"error": str(exc)}
            return {"path": saved, "size": result_image.size, "key": key, "label": label,
                    "params": params, "verify": verify_info, "verify_enabled": verify,
                    "jpeg_quality": jpeg_quality,
                    "elapsed": time.perf_counter() - started}

        self.run_btn.configure(state="disabled")
        started = self.run_task("执行攻击模拟", worker, on_success=self._on_done,
                                on_error=self._on_error, cancelable=False)
        if not started:
            self.run_btn.configure(state="normal")

    def _on_error(self, exc: Exception, tb: str):
        try:
            self.run_btn.configure(state="normal")
        except tk.TclError:
            pass
        msg = getattr(exc, "message", str(exc))
        self.error_var.set(f"攻击模拟失败：{msg}")
        self._write_info(f"攻击模拟失败：{msg}", status="error", title="攻击模拟失败")
        self.reveal_widget(self.result_panel)
        self.log(f"攻击模拟失败：{msg}\n{tb}")
        self.toast(f"攻击模拟失败：{msg}", kind="error")

    def _on_done(self, info: dict):
        try:
            self.run_btn.configure(state="normal")
        except tk.TclError:
            pass
        self._last_info = info
        self.preview.set_image(info["path"])
        params_text = ", ".join(f"{k}={v}" for k, v in info["params"].items())
        lines = [
            f"攻击类型：{info['label']}",
            f"参数：{params_text}",
            f"输出文件：{info['path']}",
            f"输出尺寸：{info['size'][0]} × {info['size'][1]}",
        ]
        v = info.get("verify")
        status = "已攻击（未验证）"
        if info.get("verify_enabled", True):
            if v is None:
                status = "未检出"
                lines.append("水印验证：未检测到水印（可尝试恢复页或调整强度后重新生成）")
            elif "error" in v:
                status = "验证异常"
                lines.append(f"水印验证异常：{v['error']}")
            else:
                status = "验证成功"
                lines.append(f"水印验证：成功  文本={v.get('text')!r}")
                lines.append(f"algorithm={v.get('algorithm')} extended={v.get('extended')} "
                             f"confidence={v.get('confidence')} block_count={v.get('block_count')}")
        lines.append(f"耗时：{info.get('elapsed', 0):.2f} 秒")
        kind = "success" if status in ("验证成功", "已攻击（未验证）") else "warning"
        self._write_info("\n".join(lines), status=kind, title="攻击模拟完成")
        if status == "未检出":
            if info.get("key") == "rotate_resize":
                self.result_panel.set_hint("缩放/旋转后的图片：请到“几何恢复”页选择“无原图缩放+旋转联合搜索”恢复并提取"
                                           "（仅固定帧盲水印，载荷 ≤ 58 字节）。")
            else:
                self.result_panel.set_hint("攻击后未检出水印：可到“几何恢复”页尝试恢复，或在生成时提高强度后重试。")
        elif status == "验证异常":
            self.result_panel.set_hint("水印验证过程出错：请查看运行日志中的详细错误。")
        else:
            self.result_panel.set_hint("下一步：可继续尝试其他攻击类型，或在“攻击历史记录”中导出结果。")
        self.error_var.set("")
        self._append_history(info, status)
        self.log(f"攻击模拟完成：{info['label']} -> {info['path']}（{status}）")
        self.toast(f"攻击模拟完成：{status}", kind="success" if status in ("验证成功", "已攻击（未验证）") else "warning")
        self.reveal_widget(self.result_panel)
        self.app.emit("result", "attack", info)

    def _status_of(self, info: dict) -> str:
        if not info.get("verify_enabled", True):
            return "已攻击（未验证）"
        v = info.get("verify")
        if v is None:
            return "未检出"
        if "error" in v:
            return "验证异常"
        return "验证成功"

    def _append_history(self, info: dict, status: str):
        record = dict(info)
        record["time"] = datetime.now().strftime("%H:%M:%S")
        record["status"] = status
        self._history.append(record)
        if not self.only_failed_history.get() or status in ("未检出", "验证异常"):
            self._insert_history_row(record)
        self._update_history_count()

    def _insert_history_row(self, record: dict):
        params_text = ", ".join(f"{k}={v}" for k, v in record.get("params", {}).items())
        label = f"{record.get('label', '')} · {params_text}"
        v = record.get("verify")
        text = "（未验证）"
        if isinstance(v, dict):
            text = v.get("text") or v.get("error") or ""
        item = self.history_tree.insert("", "end", values=(
            record.get("time", ""), label, record.get("status", ""), text, record.get("path", "")))
        self.history_tree.see(item)

    def _refresh_history_view(self):
        self.history_tree.delete(*self.history_tree.get_children())
        for record in self._history:
            if self.only_failed_history.get() and record.get("status") not in ("未检出", "验证异常"):
                continue
            self._insert_history_row(record)
        self._update_history_count()

    def _update_history_count(self):
        total = len(self._history)
        if not total:
            self.history_count_var.set("暂无攻击记录")
            return
        failed = sum(1 for r in self._history if r.get("status") in ("未检出", "验证异常"))
        self.history_count_var.set(f"共 {total} 次攻击 · 失败/异常 {failed}")

    def _on_history_double_click(self, _event=None):
        item = self.history_tree.focus()
        if not item:
            return
        values = self.history_tree.item(item, "values")
        if len(values) >= 5 and values[4]:
            path = Path(str(values[4]))
            if path.exists():
                open_path_external(path)
                return
        if len(values) >= 4:
            copy_to_clipboard(self, str(values[3]))
            self.toast("提取文本已复制", kind="success")

    def _clear_history(self):
        if not self._history:
            return
        self._history.clear()
        self.history_tree.delete(*self.history_tree.get_children())
        self._update_history_count()
        self.toast("已清空攻击历史")

    def _export_history(self):
        if not self._history:
            self.toast("暂无攻击历史可导出", kind="warning")
            return
        initialdir = None
        if self.config is not None:
            initialdir = self.config.get("default_output_dir", "") or self.config.recent_dir("save") or None
        path = filedialog.asksaveasfilename(parent=self, title="导出攻击历史 JSON",
                                            initialdir=initialdir or None,
                                            initialfile="attack_history.json",
                                            defaultextension=".json", filetypes=[("JSON", "*.json")])
        if not path:
            return
        try:
            Path(path).write_text(json.dumps(self._history, ensure_ascii=False, indent=2), encoding="utf-8")
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"攻击历史已导出：{path}")
            self.toast("攻击历史已导出", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"导出失败：{exc}")
            self.toast(f"导出失败：{exc}", kind="error")

    def _open_output_file(self):
        path = self._last_info.get("path") or self.output_picker.get()
        if path and Path(path).exists():
            open_path_external(Path(path))
        else:
            self.toast("输出文件尚不存在", kind="warning")

    def _copy_json(self):
        if not self._last_info:
            self.toast("暂无攻击结果可复制", kind="warning")
            return
        copy_to_clipboard(self, json.dumps(self._last_info, ensure_ascii=False, indent=2))
        self.toast("已复制攻击结果 JSON", kind="success")
        self.log("已复制攻击结果 JSON")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True

    def _write_info(self, text: str, status: Optional[str] = None, title: str = "") -> None:
        """写入结果区；自动把“字段：值”拆成明细，无字段的部分作为主结果。"""
        self.result_panel.show_text_report(text, status=status, title=title)

    def _copy_info(self):
        copy_to_clipboard(self, self.info_text.get("1.0", "end-1c"))
        self.log("已复制攻击结果信息")