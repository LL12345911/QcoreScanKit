"""几何恢复页签：无原图裁剪自动恢复、旋转/透视自动与手动恢复、原图+模板裁剪匹配。"""

from __future__ import annotations

from typing import Optional

import json
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .. import recovery, watermark
from .common import (
    BaseTab, ImagePreview, PathPicker, ResultPanel, ScrollableFrame, copy_to_clipboard,
    first_image_path, make_text, parse_float, parse_int, save_image_smart,
)


MODES = [
    "no_original_crop_auto（无原图裁切自动提取）",
    "scale_rotate_auto（无原图缩放+旋转联合搜索）",
    "rotation_auto（自动纠正旋转）",
    "perspective_auto（自动纠正透视）",
    "crop_template（原图+模板裁剪匹配）",
    "rotate_manual（手动旋转恢复）",
    "perspective_manual（手动透视恢复）",
]
MODE_KEYS = ["crop_auto", "scale_rotate_auto", "rotation_auto", "perspective_auto",
             "crop_template", "rotate_manual", "perspective_manual"]
MODE_LABELS = {
    "crop_auto": "无原图裁切自动提取",
    "scale_rotate_auto": "无原图缩放+旋转联合搜索",
    "rotation_auto": "自动纠正旋转",
    "perspective_auto": "自动纠正透视",
    "crop_template": "原图+模板裁剪匹配",
    "rotate_manual": "手动旋转恢复",
    "perspective_manual": "手动透视恢复",
}


class RecoveryTab(BaseTab):
    title = "几何恢复"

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

        ttk.Label(left, text="几何恢复与裁剪检测", style="Title.TLabel").pack(anchor="w")
        ttk.Label(left, text="从旋转、透视、裁剪、截屏边框中恢复水印或重建原图。",
                  style="Subtitle.TLabel").pack(anchor="w", pady=(2, 10))

        img_box = ttk.Labelframe(left, text="输入图片", padding=10)
        img_box.pack(fill="x", pady=(0, 10))
        self.image_picker = PathPicker(img_box, self.theme, "图片路径", on_change=self._on_image_changed)
        self.image_picker.pack(fill="x")

        cfg = ttk.Labelframe(left, text="恢复模式与参数", padding=10)
        cfg.pack(fill="x", pady=(0, 10))
        self.mode_choice = ttk.Combobox(cfg, state="readonly", values=MODES)
        self.mode_choice.current(0)
        self.mode_choice.pack(fill="x")
        self.mode_choice.bind("<<ComboboxSelected>>", lambda *_: self._show_mode())
        self.mode_desc_var = tk.StringVar(value="")
        self._mode_desc_holder = ttk.Frame(cfg, height=44)
        self._mode_desc_holder.pack(fill="x", pady=(4, 0))
        self._mode_desc_holder.pack_propagate(False)
        ttk.Label(self._mode_desc_holder, textvariable=self.mode_desc_var, style="Muted.TLabel",
                  wraplength=520, justify="left", anchor="nw").pack(fill="both", expand=True)
        self.holder = ttk.Frame(cfg)
        self.holder.pack(fill="x", pady=(8, 0))
        self.frames: dict[str, ttk.Frame] = {}

        # crop_auto
        f = ttk.Frame(self.holder)
        self.frames["crop_auto"] = f
        self.crop_rotation_aware = tk.BooleanVar(value=True)
        ttk.Checkbutton(f, text="启用旋转感知搜索（rotation-aware，较慢但覆盖旋转裁剪）",
                        variable=self.crop_rotation_aware).pack(anchor="w")
        row = ttk.Frame(f)
        row.pack(fill="x", pady=(6, 0))
        ttk.Label(row, text="超时秒数（0 表示不限时）").pack(side="left")
        self.crop_timeout = tk.StringVar(value="60")
        ttk.Entry(row, textvariable=self.crop_timeout, width=8).pack(side="left", padx=(8, 0))
        ttk.Label(f, text="直接输出提取结果（无原图裁剪自动恢复只返回水印文本与置信度，不重建图片）",
                  style="Muted.TLabel").pack(anchor="w", pady=(6, 0))

        # scale_rotate_auto（缩放 + 旋转联合搜索）
        f = ttk.Frame(self.holder)
        self.frames["scale_rotate_auto"] = f
        row = ttk.Frame(f)
        row.pack(fill="x")
        ttk.Label(row, text="超时秒数").pack(side="left")
        self.geo_timeout = tk.StringVar(value="10")
        ttk.Entry(row, textvariable=self.geo_timeout, width=8).pack(side="left", padx=(8, 14))
        self.geo_allow_upscale = tk.BooleanVar(value=True)
        ttk.Checkbutton(row, text="允许放大还原（图片被缩小后需要）",
                        variable=self.geo_allow_upscale).pack(side="left")
        ttk.Label(f, text="适用：固定帧盲水印（载荷 ≤ 58 字节）经整体缩放、带纯色填充角的小角度旋转（约 0.15°..20°）、"
                          "两者叠加或 90° 整转 + 缩放。",
                  style="Muted.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(6, 0))

        # rotation_auto
        f = ttk.Frame(self.holder)
        self.frames["rotation_auto"] = f
        row = ttk.Frame(f)
        row.pack(fill="x")
        ttk.Label(row, text="输出尺寸（留空则使用原图尺寸）").pack(side="left")
        self.rot_auto_w = tk.StringVar(value="")
        self.rot_auto_h = tk.StringVar(value="")
        ttk.Entry(row, textvariable=self.rot_auto_w, width=7).pack(side="left", padx=(8, 3))
        ttk.Label(row, text="×").pack(side="left")
        ttk.Entry(row, textvariable=self.rot_auto_h, width=7).pack(side="left", padx=(3, 0))

        # perspective_auto
        f = ttk.Frame(self.holder)
        self.frames["perspective_auto"] = f
        row = ttk.Frame(f)
        row.pack(fill="x")
        ttk.Label(row, text="输出尺寸（留空则使用原图尺寸）").pack(side="left")
        self.pers_auto_w = tk.StringVar(value="")
        self.pers_auto_h = tk.StringVar(value="")
        ttk.Entry(row, textvariable=self.pers_auto_w, width=7).pack(side="left", padx=(8, 3))
        ttk.Label(row, text="×").pack(side="left")
        ttk.Entry(row, textvariable=self.pers_auto_h, width=7).pack(side="left", padx=(3, 0))

        # crop_template
        f = ttk.Frame(self.holder)
        self.frames["crop_template"] = f
        self.template_picker = PathPicker(f, self.theme, "模板/裁剪图")
        self.template_picker.pack(fill="x")
        self.original_for_template = PathPicker(f, self.theme, "原图（可选）")
        self.original_for_template.pack(fill="x", pady=(4, 0))
        row = ttk.Frame(f)
        row.pack(fill="x", pady=(4, 0))
        ttk.Label(row, text="minScale").pack(side="left")
        self.min_scale = tk.StringVar(value="0.5")
        ttk.Entry(row, textvariable=self.min_scale, width=7).pack(side="left", padx=(4, 12))
        ttk.Label(row, text="maxScale").pack(side="left")
        self.max_scale = tk.StringVar(value="2.0")
        ttk.Entry(row, textvariable=self.max_scale, width=7).pack(side="left", padx=(4, 12))
        ttk.Label(row, text="searchCount").pack(side="left")
        self.search_count = tk.StringVar(value="200")
        ttk.Entry(row, textvariable=self.search_count, width=7).pack(side="left", padx=(4, 0))
        ttk.Label(f, text="若填写原图则直接按“原图+模板”估算裁剪区域并恢复；否则使用当前输入图片作为原图。",
                  style="Muted.TLabel", wraplength=520, justify="left").pack(anchor="w", pady=(6, 0))

        # rotate_manual
        f = ttk.Frame(self.holder)
        self.frames["rotate_manual"] = f
        row = ttk.Frame(f)
        row.pack(fill="x")
        ttk.Label(row, text="旋转角度（逆时针为正，可负）").pack(side="left")
        self.manual_angle = tk.StringVar(value="15")
        ttk.Entry(row, textvariable=self.manual_angle, width=8).pack(side="left", padx=(8, 12))
        ttk.Label(row, text="输出宽 × 高").pack(side="left")
        self.manrot_w = tk.StringVar(value="")
        self.manrot_h = tk.StringVar(value="")
        ttk.Entry(row, textvariable=self.manrot_w, width=7).pack(side="left", padx=(4, 3))
        ttk.Label(row, text="×").pack(side="left")
        ttk.Entry(row, textvariable=self.manrot_h, width=7).pack(side="left", padx=(3, 0))

        # perspective_manual
        f = ttk.Frame(self.holder)
        self.frames["perspective_manual"] = f
        self.corner_vars = {
            "top_left": tk.StringVar(value="0,0"),
            "top_right": tk.StringVar(value="0,0"),
            "bottom_left": tk.StringVar(value="0,0"),
            "bottom_right": tk.StringVar(value="0,0"),
        }
        self.pers_w = tk.StringVar(value="600")
        self.pers_h = tk.StringVar(value="600")
        grid = ttk.Frame(f)
        grid.pack(fill="x")
        labels = [("top_left", "左上 x,y"), ("top_right", "右上 x,y"),
                  ("bottom_left", "左下 x,y"), ("bottom_right", "右下 x,y")]
        for i, (key, label) in enumerate(labels):
            row, col = divmod(i, 2)
            ttk.Label(grid, text=label).grid(row=row, column=col * 2, sticky="w", padx=(0, 4), pady=2)
            ttk.Entry(grid, textvariable=self.corner_vars[key], width=12).grid(
                row=row, column=col * 2 + 1, sticky="w", padx=(0, 18), pady=2)
        size_row = ttk.Frame(f)
        size_row.pack(fill="x", pady=(6, 0))
        ttk.Label(size_row, text="输出宽 × 高").pack(side="left")
        ttk.Entry(size_row, textvariable=self.pers_w, width=7).pack(side="left", padx=(8, 3))
        ttk.Label(size_row, text="×").pack(side="left")
        ttk.Entry(size_row, textvariable=self.pers_h, width=7).pack(side="left", padx=(3, 0))

        opts = ttk.Labelframe(left, text="执行与验证", padding=10)
        opts.pack(fill="x", pady=(0, 10))
        self.auto_extract = tk.BooleanVar(value=True)
        ttk.Checkbutton(opts, text="恢复后尝试提取水印验证", variable=self.auto_extract).pack(anchor="w")
        buttons = ttk.Frame(opts)
        buttons.pack(fill="x", pady=(10, 0))
        self.run_btn = ttk.Button(buttons, text="执行恢复", style="Accent.TButton", command=self._run)
        self.run_btn.pack(side="left")
        tools_row = ttk.Frame(opts)
        tools_row.pack(fill="x", pady=(8, 0))
        ttk.Button(tools_row, text="保存恢复图…", style="Small.TButton", command=self._save_image).pack(side="left")
        ttk.Button(tools_row, text="复制结果信息", style="Small.TButton", command=self._copy_info).pack(side="left", padx=(8, 0))
        ttk.Button(tools_row, text="复制结果 JSON", style="Small.TButton", command=self._copy_json).pack(side="left", padx=(8, 0))
        ttk.Button(tools_row, text="导出结果 JSON…", style="Small.TButton", command=self._export_json).pack(side="left", padx=(8, 0))
        self.error_var = tk.StringVar(value="")
        self.error_label = ttk.Label(opts, textvariable=self.error_var, style="Error.TLabel",
                                     wraplength=520, justify="left")
        self.error_label.pack(anchor="w", pady=(6, 0))

        ttk.Label(right, text="恢复结果预览", style="Section.TLabel").pack(anchor="w")
        self.preview = ImagePreview(right, self.theme)
        self.preview.pack(fill="x", pady=(6, 10))
        ttk.Label(right, text="恢复结果", style="Section.TLabel").pack(anchor="w")
        self.result_panel = ResultPanel(right, self.theme, height=4, show_copy=False)
        self.result_panel.pack(fill="both", expand=True, pady=(6, 0))
        self.info_text = self.result_panel.text
        self.result_panel.set_hint("选择待恢复图片与恢复模式后点击“执行恢复”，这里将显示纠正参数与水印验证结果。")

        self._last_image = None
        self._last_data: dict = {}
        self.primary_action = self._run
        self._show_mode()
        self.after_idle(self._stabilize_mode_height)

    def _stabilize_mode_height(self):
        """把所有恢复模式的参数区固定为最高一项的高度，切换模式时页面不跳动。"""
        try:
            self.update_idletasks()
            heights = [frame.winfo_reqheight() for frame in self.frames.values()]
            if heights:
                self.holder.configure(height=max(heights))
                self.holder.pack_propagate(False)
        except tk.TclError:
            pass

    def on_drop_paths(self, paths: list[str]) -> bool:
        """拖入图片时填入待恢复图片并加载预览。"""
        image = first_image_path(paths)
        if not image:
            self.toast("几何恢复页仅支持拖入图片文件；目录请拖到“批量处理”页", kind="warning")
            return False
        self.image_picker.set(image)
        self.toast(f"已载入拖入图片：{Path(image).name}", kind="success")
        self.log(f"拖入待恢复图片：{image}")
        return True

    MODE_DESCRIPTIONS = {
        "crop_auto": "无需原图：自动搜索裁剪区域并尝试 64 相位/旋转感知恢复水印文本，仅返回检测结果。",
        "scale_rotate_auto": "无需原图：从纯色填充角估计旋转角，按候选宽度在四个 90° 方向打分并验证固定帧水印，输出几何参数、还原图与提取结果。",
        "rotation_auto": "自动估计旋转角度并纠正，可留空输出尺寸使用原图尺寸，适合旋转后的整图。",
        "perspective_auto": "自动估计透视四角并做透视矫正，适合倾斜拍摄或梯形变形图片。",
        "crop_template": "已知原图或同时提供模板裁剪图时，通过尺度搜索匹配裁剪区域并重建原图。",
        "rotate_manual": "已知旋转角度时手动纠正（逆时针为正，可为负数）。",
        "perspective_manual": "已知四角坐标时手动做透视矫正，坐标为原图像素坐标。",
    }

    def _show_mode(self):
        for frame in self.frames.values():
            frame.pack_forget()
        key = MODE_KEYS[self.mode_choice.current()]
        self.frames[key].pack(fill="x", pady=(2, 0))
        self.mode_desc_var.set(self.MODE_DESCRIPTIONS.get(key, ""))
        self.error_var.set("")

    def _on_image_changed(self, path: str):
        if not path:
            return
        candidate = Path(path)
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            return
        try:
            self.preview.set_image(path)
            self.image_picker.clear_error()
            self.error_var.set("")
            self._write_info(f"已载入图片：{path}", status="idle", title="图片已载入")
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片读取失败：{exc}")

    def on_current_image_changed(self, path: str):
        if Path(path).exists() and self.image_picker.get() != path:
            self.image_picker.set(path)

    def _parse_corners(self):
        corners = []
        for key in ("top_left", "top_right", "bottom_left", "bottom_right"):
            raw = self.corner_vars[key].get().replace("，", ",")
            parts = [p for p in raw.split(",") if p.strip()]
            if len(parts) != 2:
                raise ValueError(f"{key} 格式应为 x,y")
            corners.append((parse_float(parts[0], f"{key}.x"), parse_float(parts[1], f"{key}.y")))
        return corners

    def _output_size(self, w_var, h_var, fallback: tuple[int, int]):
        w_text = w_var.get().strip()
        h_text = h_var.get().strip()
        if not w_text and not h_text:
            return fallback
        return parse_int(w_text, "输出宽"), parse_int(h_text, "输出高")

    def _run(self):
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
        mode = MODE_KEYS[self.mode_choice.current()]
        verify = bool(self.auto_extract.get())
        try:
            params: dict = {}
            if mode == "crop_auto":
                timeout = parse_float(self.crop_timeout.get(), "超时秒数")
                if timeout < 0:
                    raise ValueError("超时秒数不能为负")
                params = {"rotation_aware": bool(self.crop_rotation_aware.get()), "timeout": timeout}
            elif mode == "scale_rotate_auto":
                timeout = parse_float(self.geo_timeout.get(), "超时秒数")
                if timeout <= 0:
                    raise ValueError("超时秒数需大于 0（建议 10 秒左右）")
                params = {"timeout": timeout, "allow_upscale": bool(self.geo_allow_upscale.get())}
            elif mode == "rotation_auto":
                params = {"w": self.rot_auto_w.get().strip(), "h": self.rot_auto_h.get().strip()}
            elif mode == "perspective_auto":
                params = {"w": self.pers_auto_w.get().strip(), "h": self.pers_auto_h.get().strip()}
            elif mode == "crop_template":
                template = self.template_picker.get()
                if not template or not Path(template).exists():
                    raise ValueError("请选择模板/裁剪图")
                params = {
                    "template": template,
                    "original": self.original_for_template.get().strip(),
                    "min_scale": parse_float(self.min_scale.get(), "minScale"),
                    "max_scale": parse_float(self.max_scale.get(), "maxScale"),
                    "search_count": parse_int(self.search_count.get(), "searchCount"),
                }
                if params["min_scale"] <= 0 or params["max_scale"] < params["min_scale"] or params["search_count"] <= 0:
                    raise ValueError("裁剪搜索参数非法：需 0 < minScale <= maxScale 且 searchCount > 0")
            elif mode == "rotate_manual":
                params = {"angle": parse_float(self.manual_angle.get(), "旋转角度"),
                          "w": self.manrot_w.get().strip(), "h": self.manrot_h.get().strip()}
            else:
                params = {"corners": self._parse_corners(),
                          "w": parse_int(self.pers_w.get(), "输出宽"),
                          "h": parse_int(self.pers_h.get(), "输出高")}
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", kind="error")
            return

        self.run_btn.configure(state="disabled")

        def worker():
            img = Image.open(src)
            img.load()
            orig_size = img.size
            out_img = None
            details: dict = {}
            if mode == "crop_auto":
                if params["rotation_aware"]:
                    if params["timeout"] > 0:
                        res = recovery.extract_crop_auto_rotation_aware_with_timeout(img, params["timeout"])
                    else:
                        res = recovery.extract_crop_auto_rotation_aware(img)
                else:
                    if params["timeout"] > 0:
                        res = recovery.extract_crop_auto_with_timeout(img, params["timeout"])
                    else:
                        res = recovery.extract_crop_auto(img)
                details["result"] = res.json_dict()
                return {"mode": mode, "image": None, "details": details, "params": params}
            if mode == "scale_rotate_auto":
                estimate = recovery.estimate_geometry_auto(img, params["timeout"], params["allow_upscale"])
                out_img = recovery.apply_geometry(img, estimate)
                details["geometry"] = {
                    "width": int(estimate.width),
                    "height": int(estimate.height),
                    "rotation_degrees": round(float(estimate.rotation_degrees), 3),
                    "quarter_turns": int(estimate.quarter_turns),
                    "score": round(float(estimate.score), 4),
                }
            elif mode == "rotation_auto":
                size = self._output_size(_SimpleVar(params["w"]), _SimpleVar(params["h"]), orig_size)
                out_img, angle = recovery.recover_rotation_auto(img, size)
                details["angle"] = angle
            elif mode == "perspective_auto":
                size = self._output_size(_SimpleVar(params["w"]), _SimpleVar(params["h"]), orig_size)
                out_img, quad = recovery.recover_perspective_auto(img, size)
                details["quad"] = {
                    "top_left": quad.top_left, "top_right": quad.top_right,
                    "bottom_left": quad.bottom_left, "bottom_right": quad.bottom_right,
                }
            elif mode == "crop_template":
                template_img = Image.open(params["template"])
                template_img.load()
                original_img = img
                if params["original"]:
                    original_img = Image.open(params["original"])
                    original_img.load()
                opts = recovery.CropSearchOptions(min_scale=params["min_scale"],
                                                  max_scale=params["max_scale"],
                                                  search_count=params["search_count"])
                match = recovery.estimate_crop_parameters(original_img, template_img, opts)
                if match is None:
                    raise RuntimeError("原图+模板裁剪匹配失败：未找到可信裁剪区域")
                details["match"] = match.json_dict()
                out_img = recovery.recover_crop(template_img, match.crop_rect, match.original_size)
                if verify:
                    res = recovery.extract_crop_template(template_img, match.crop_rect, match.original_size)
                    details["result"] = res.json_dict() if res is not None else None
                return {"mode": mode, "image": out_img, "details": details, "params": params}
            elif mode == "rotate_manual":
                size = self._output_size(_SimpleVar(params["w"]), _SimpleVar(params["h"]), orig_size)
                out_img = recovery.recover_rotation(img, params["angle"], size)
            else:
                out_img = recovery.recover_perspective(img, params["corners"], (params["w"], params["h"]))
            if verify and out_img is not None:
                try:
                    res = watermark.extract(out_img, error_on_failure=False)
                    details["result"] = res.json_dict() if res is not None else None
                except Exception as exc:  # noqa: BLE001
                    details["result"] = {"error": str(exc)}
            return {"mode": mode, "image": out_img, "details": details, "params": params}

        started = self.run_task("几何恢复", worker, on_success=self._on_done,
                                on_error=lambda exc, tb: self._on_error(exc, tb))
        if not started:
            self.run_btn.configure(state="normal")

    def _on_done(self, data: dict):
        self.run_btn.configure(state="normal")
        self._last_data = data
        details = data["details"]
        out_img = data.get("image")
        if out_img is not None:
            self._last_image = out_img
            self.preview.set_image(out_img)
        mode = data["mode"]
        lines = [f"模式：{MODE_LABELS.get(mode, mode)}"]
        if "geometry" in details:
            g = details["geometry"]
            lines.append(f"几何参数：还原尺寸 {g['width']} × {g['height']}，逆时针旋转 {g['rotation_degrees']:.2f}°，"
                         f"90° 整转 {g['quarter_turns']} 次，横带得分 {g['score']:.2f}")
        if "angle" in details:
            lines.append(f"检测/纠正角度：{details['angle']}°")
        if "quad" in details:
            qd = details["quad"]
            lines.append(f"检测四角：TL={qd['top_left']} TR={qd['top_right']} BL={qd['bottom_left']} BR={qd['bottom_right']}")
        if "match" in details:
            m = details["match"]
            lines.append(f"裁剪匹配：rect=({m['x1']:.1f}, {m['y1']:.1f}, {m['x2']:.1f}, {m['y2']:.1f}) "
                         f"original={m['original_width']:.0f}×{m['original_height']:.0f} "
                         f"score={m['score']:.4f} scale={m['scale']:.4f}")
        result = details.get("result")
        verify_skipped = "result" not in details and mode != "crop_auto"
        if result is not None:
            if "error" in result:
                lines.append(f"水印提取异常：{result['error']}")
            else:
                lines.append(f"水印提取成功：文本={result.get('text')!r}")
                lines.append(f"algorithm={result.get('algorithm')} extended={result.get('extended')} "
                             f"confidence={result.get('confidence')} block_count={result.get('block_count')}")
        elif verify_skipped:
            lines.append("未执行水印提取验证")
        if out_img is not None:
            lines.append(f"恢复图尺寸：{out_img.width} × {out_img.height}")
        kind = "success"
        if isinstance(result, dict) and "error" in result:
            kind = "error"
        elif verify_skipped:
            kind = "success"
        elif result is None or (isinstance(result, dict) and "error" not in result and not result.get("valid", True)):
            kind = "warning"
        self._write_info("\n".join(lines), status=kind, title="几何恢复完成")
        if kind == "warning":
            if mode == "scale_rotate_auto":
                warning_text = ("未检测到水印：该模式仅支持固定帧盲水印（载荷 ≤ 58 字节），旋转需带纯色填充角；"
                                "可适当增大超时秒数后重试。")
            else:
                warning_text = "未检测到水印：可尝试“无原图裁切自动提取（启用旋转感知）”，或调整原图/模板参数后重试。"
            self.result_panel.set_hint(warning_text)
        elif kind == "error":
            warning_text = ""
            self.result_panel.set_hint("水印提取过程出错：请查看运行日志中的详细错误。")
        elif verify_skipped:
            warning_text = ""
            self.result_panel.set_hint("已完成几何恢复：可“保存恢复图”，或勾选“恢复后尝试提取水印验证”重新执行。")
        else:
            warning_text = ""
            self.result_panel.set_hint("下一步：可“保存恢复图”，或到“提取水印”页对恢复图再次提取。")
        if verify_skipped:
            self.error_var.set("")
        elif result is not None and not isinstance(result, dict):
            self.error_var.set("")
        elif isinstance(result, dict) and result.get("text") and "error" not in result:
            self.error_var.set("")
        elif isinstance(result, dict) and "error" in result:
            self.error_var.set(f"水印提取异常：{result['error']}")
        elif result is None or (isinstance(result, dict) and "error" not in result and not result.get("valid", True)):
            self.error_var.set(warning_text)
        else:
            self.error_var.set("")
        self.reveal_widget(self.result_panel)
        self.log(f"几何恢复完成：{mode}")
        self.toast("几何恢复完成", kind="success" if kind != "error" else "error")
        self.app.emit("result", "recovery", {"mode": mode, **details})

    def _on_error(self, exc: Exception, tb: str):
        self.run_btn.configure(state="normal")
        msg = getattr(exc, "message", str(exc))
        code = getattr(exc, "code", None)
        self._write_info(f"几何恢复失败：{msg}\n错误码：{code if code is not None else '无'}",
                         status="error", title="几何恢复失败")
        index = self.mode_choice.current()
        mode = MODE_KEYS[index] if 0 <= index < len(MODE_KEYS) else ""
        if mode == "scale_rotate_auto":
            self.result_panel.set_hint("排查建议：该模式仅支持固定帧盲水印（载荷 ≤ 58 字节），旋转需带纯色填充角；"
                                       "可增大超时秒数后重试，或换用“无原图裁切自动提取”。")
        else:
            self.result_panel.set_hint("排查建议：确认“待恢复图片”与“原图/模板”选择正确；裁剪类恢复需要提供原图。")
        self.error_var.set(f"几何恢复失败：{msg}")
        self.reveal_widget(self.result_panel)
        self.log(f"几何恢复失败：{msg}\n{tb}")
        self.toast(f"几何恢复失败：{msg}", kind="error")

    def _save_image(self):
        if self._last_image is None:
            self.error_var.set("当前没有可保存的恢复图（无原图裁剪自动恢复只输出提取结果）")
            self.toast("当前没有可保存的恢复图", kind="warning")
            return
        initialdir = None
        if self.config is not None:
            initialdir = self.config.get("default_output_dir", "") or self.config.recent_dir("save") or None
        path = filedialog.asksaveasfilename(parent=self, title="保存恢复图", initialdir=initialdir or None,
                                            initialfile="recovered.png",
                                            defaultextension=".png",
                                            filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        if not path:
            return
        try:
            saved = save_image_smart(self._last_image, path)
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"恢复图已保存：{saved}")
            self.toast("恢复图已保存", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"保存失败：{exc}")
            self.toast(f"保存失败：{exc}", kind="error")

    def _write_info(self, text: str, status: Optional[str] = None, title: str = "") -> None:
        """写入结果区；自动把“字段：值”拆成明细，无字段的部分作为主结果。"""
        self.result_panel.show_text_report(text, status=status, title=title)

    def _copy_info(self):
        text = self.info_text.get("1.0", "end-1c").strip()
        if not text:
            self.toast("暂无恢复详情可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.log("已复制恢复详情")
        self.toast("已复制恢复详情", kind="success")

    def _copy_json(self):
        if not self._last_data:
            self.toast("暂无恢复结果可复制", kind="warning")
            return
        copy_to_clipboard(self, json.dumps(self._last_data, ensure_ascii=False, indent=2, default=str))
        self.toast("已复制恢复结果 JSON", kind="success")
        self.log("已复制恢复结果 JSON")

    def _export_json(self):
        if not self._last_data:
            self.toast("暂无恢复结果可导出", kind="warning")
            return
        initialdir = None
        if self.config is not None:
            initialdir = self.config.get("default_output_dir", "") or self.config.recent_dir("save") or None
        path = filedialog.asksaveasfilename(parent=self, title="导出恢复结果 JSON",
                                            initialdir=initialdir or None,
                                            initialfile="recovery_result.json",
                                            defaultextension=".json", filetypes=[("JSON", "*.json")])
        if not path:
            return
        try:
            Path(path).write_text(json.dumps(self._last_data, ensure_ascii=False, indent=2, default=str),
                                  encoding="utf-8")
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"恢复结果已导出：{path}")
            self.toast("恢复结果已导出", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.error_var.set(f"导出失败：{exc}")
            self.toast(f"导出失败：{exc}", kind="error")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True


class _SimpleVar:
    """让 _output_size 同时接受 StringVar 与纯字符串。"""

    def __init__(self, text: str):
        self._text = text

    def get(self) -> str:
        return self._text