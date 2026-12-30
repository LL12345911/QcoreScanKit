"""几何恢复页签（PySide6）：无原图裁剪自动恢复、旋转/透视自动与手动恢复、原图+模板裁剪匹配。"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QLineEdit,
    QStackedWidget, QVBoxLayout, QWidget,
)

from .. import recovery, watermark
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_label, make_scroll_body, parse_float,
    parse_int, save_image_smart, set_active,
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

    MODE_DESCRIPTIONS = {
        "crop_auto": "无需原图：自动搜索裁剪区域并尝试 64 相位/旋转感知恢复水印文本，仅返回检测结果。",
        "scale_rotate_auto": "无需原图：从纯色填充角估计旋转角，按候选宽度在四个 90° 方向打分并验证固定帧水印，输出几何参数、还原图与提取结果。",
        "rotation_auto": "自动估计旋转角度并纠正，可留空输出尺寸使用原图尺寸，适合旋转后的整图。",
        "perspective_auto": "自动估计透视四角并做透视矫正，适合倾斜拍摄或梯形变形图片。",
        "crop_template": "已知原图或同时提供模板裁剪图时，通过尺度搜索匹配裁剪区域并重建原图。",
        "rotate_manual": "已知旋转角度时手动纠正（逆时针为正，可为负数）。",
        "perspective_manual": "已知四角坐标时手动做透视矫正，坐标为原图像素坐标。",
    }

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._last_image: Optional[Image.Image] = None
        self._last_data: dict = {}
        self.frames: dict[str, QWidget] = {}
        self._build_ui()
        self._show_mode()
        self._stabilize_mode_height()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        grid = QGridLayout()
        grid.setHorizontalSpacing(14)
        grid.setVerticalSpacing(10)
        body.addLayout(grid)
        left_col = QVBoxLayout()
        left_col.setSpacing(10)
        right_col = QVBoxLayout()
        right_col.setSpacing(10)
        grid.addLayout(left_col, 0, 0)
        grid.addLayout(right_col, 0, 1)
        grid.setColumnStretch(0, 3)
        grid.setColumnStretch(1, 2)

        left_col.addWidget(make_label("几何恢复与裁剪检测", "title"))
        sub = make_label("从旋转、透视、裁剪、截屏边框中恢复水印或重建原图。", "hint")
        sub.setWordWrap(True)
        left_col.addWidget(sub)

        img_card = Card("输入图片")
        self.image_picker = PathPicker(img_card, "", "open", on_change=self._on_image_changed)
        img_card.body.addWidget(self.image_picker)
        left_col.addWidget(img_card)

        cfg_card = Card("恢复模式与参数")
        self.mode_choice = QComboBox()
        self.mode_choice.addItems(MODES)
        self.mode_choice.currentIndexChanged.connect(self._show_mode)
        cfg_card.body.addWidget(self.mode_choice)
        self.mode_desc_label = QLabel("")
        self.mode_desc_label.setObjectName("hint")
        self.mode_desc_label.setWordWrap(True)
        self.mode_desc_label.setFixedHeight(44)
        self.mode_desc_label.setAlignment(self.mode_desc_label.alignment() | 0x40)  # AlignLeft|AlignTop
        cfg_card.body.addWidget(self.mode_desc_label)
        self.holder = QStackedWidget()
        self.holder.setObjectName("recoveryHolder")
        self._build_mode_frames()
        cfg_card.body.addWidget(self.holder)
        left_col.addWidget(cfg_card)

        opts_card = Card("执行与验证")
        self.auto_extract = QCheckBox("恢复后尝试提取水印验证")
        self.auto_extract.setChecked(True)
        opts_card.body.addWidget(self.auto_extract)
        # 按钮分两行排列：单行 5 个按钮会把左列最小宽度顶到 627，窄窗口下右侧预览被挤成 183 宽
        btns = QGridLayout()
        btns.setHorizontalSpacing(8)
        btns.setVerticalSpacing(8)
        self.run_btn = make_button("执行恢复", "primary", self._run)
        self.save_btn = make_button("保存恢复图…", "secondary", self._save_image)
        self.copy_info_btn = make_button("复制结果信息", "secondary", self._copy_info)
        self.copy_json_btn = make_button("复制结果 JSON", "secondary", self._copy_json)
        self.export_json_btn = make_button("导出结果 JSON…", "secondary", self._export_json)
        btns.addWidget(self.run_btn, 0, 0)
        btns.addWidget(self.save_btn, 0, 1)
        btns.addWidget(self.copy_info_btn, 0, 2)
        btns.addWidget(self.copy_json_btn, 1, 0)
        btns.addWidget(self.export_json_btn, 1, 1)
        btns.setColumnStretch(3, 1)
        opts_card.body.addLayout(btns)
        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        opts_card.body.addWidget(self.error_label)
        left_col.addWidget(opts_card)
        left_col.addStretch(1)

        right_col.addWidget(make_label("恢复结果预览", "section"))
        self.preview = ImagePreview(None, min_height=260)
        self.preview.setMinimumHeight(270)
        right_col.addWidget(self.preview)
        right_col.addWidget(make_label("恢复结果", "section"))
        self.result_panel = ResultPanel(None, height=180, show_copy=False)
        self.info_text = self.result_panel.text
        self.result_panel.set_hint("选择待恢复图片与恢复模式后点击“执行恢复”，这里将显示纠正参数与水印验证结果。")
        right_col.addWidget(self.result_panel, 1)

    def _line_edit(self, text: str, width: int = 72) -> QLineEdit:
        e = QLineEdit(text)
        e.setFixedWidth(width)
        return e

    def _build_mode_frames(self) -> None:
        # crop_auto
        f = QWidget()
        lay = QVBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        self.crop_rotation_aware = QCheckBox("启用旋转感知搜索（rotation-aware，较慢但覆盖旋转裁剪）")
        self.crop_rotation_aware.setChecked(True)
        lay.addWidget(self.crop_rotation_aware)
        row = QHBoxLayout()
        row.addWidget(make_label("超时秒数（0 表示不限时）", "muted"))
        self.crop_timeout = self._line_edit("60")
        row.addWidget(self.crop_timeout)
        row.addStretch(1)
        lay.addLayout(row)
        note = make_label("直接输出提取结果（无原图裁剪自动恢复只返回水印文本与置信度，不重建图片）", "hint")
        note.setWordWrap(True)
        lay.addWidget(note)
        self.frames["crop_auto"] = f
        self.holder.addWidget(f)

        # scale_rotate_auto
        f = QWidget()
        lay = QVBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        row = QHBoxLayout()
        row.addWidget(make_label("超时秒数", "muted"))
        self.geo_timeout = self._line_edit("10")
        row.addWidget(self.geo_timeout)
        self.geo_allow_upscale = QCheckBox("允许放大还原（图片被缩小后需要）")
        self.geo_allow_upscale.setChecked(True)
        row.addWidget(self.geo_allow_upscale)
        row.addStretch(1)
        lay.addLayout(row)
        note = make_label("适用：固定帧盲水印（载荷 ≤ 58 字节）经整体缩放、带纯色填充角的小角度旋转（约 0.15°..20°）、"
                          "两者叠加或 90° 整转 + 缩放。", "hint")
        note.setWordWrap(True)
        lay.addWidget(note)
        self.frames["scale_rotate_auto"] = f
        self.holder.addWidget(f)

        # rotation_auto
        f = QWidget()
        lay = QHBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        lay.addWidget(make_label("输出尺寸（留空则使用原图尺寸）", "muted"))
        self.rot_auto_w = self._line_edit("")
        self.rot_auto_h = self._line_edit("")
        lay.addWidget(self.rot_auto_w)
        lay.addWidget(make_label("×", "muted"))
        lay.addWidget(self.rot_auto_h)
        lay.addStretch(1)
        self.frames["rotation_auto"] = f
        self.holder.addWidget(f)

        # perspective_auto
        f = QWidget()
        lay = QHBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        lay.addWidget(make_label("输出尺寸（留空则使用原图尺寸）", "muted"))
        self.pers_auto_w = self._line_edit("")
        self.pers_auto_h = self._line_edit("")
        lay.addWidget(self.pers_auto_w)
        lay.addWidget(make_label("×", "muted"))
        lay.addWidget(self.pers_auto_h)
        lay.addStretch(1)
        self.frames["perspective_auto"] = f
        self.holder.addWidget(f)

        # crop_template
        f = QWidget()
        lay = QVBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        self.template_picker = PathPicker(f, "模板/裁剪图", "open")
        self.original_for_template = PathPicker(f, "原图（可选）", "open")
        lay.addWidget(self.template_picker)
        lay.addWidget(self.original_for_template)
        row = QHBoxLayout()
        row.addWidget(make_label("minScale", "muted"))
        self.min_scale = self._line_edit("0.5")
        row.addWidget(self.min_scale)
        row.addWidget(make_label("maxScale", "muted"))
        self.max_scale = self._line_edit("2.0")
        row.addWidget(self.max_scale)
        row.addWidget(make_label("searchCount", "muted"))
        self.search_count = self._line_edit("200")
        row.addWidget(self.search_count)
        row.addStretch(1)
        lay.addLayout(row)
        note = make_label("若填写原图则直接按“原图+模板”估算裁剪区域并恢复；否则使用当前输入图片作为原图。", "hint")
        note.setWordWrap(True)
        lay.addWidget(note)
        self.frames["crop_template"] = f
        self.holder.addWidget(f)

        # rotate_manual
        f = QWidget()
        lay = QHBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        lay.addWidget(make_label("旋转角度（逆时针为正，可负）", "muted"))
        self.manual_angle = self._line_edit("15")
        lay.addWidget(self.manual_angle)
        lay.addWidget(make_label("输出宽 × 高", "muted"))
        self.manrot_w = self._line_edit("")
        self.manrot_h = self._line_edit("")
        lay.addWidget(self.manrot_w)
        lay.addWidget(make_label("×", "muted"))
        lay.addWidget(self.manrot_h)
        lay.addStretch(1)
        self.frames["rotate_manual"] = f
        self.holder.addWidget(f)

        # perspective_manual
        f = QWidget()
        lay = QVBoxLayout(f)
        lay.setContentsMargins(0, 4, 0, 0)
        grid = QGridLayout()
        grid.setHorizontalSpacing(8)
        grid.setVerticalSpacing(4)
        labels = [("top_left", "左上 x,y"), ("top_right", "右上 x,y"),
                  ("bottom_left", "左下 x,y"), ("bottom_right", "右下 x,y")]
        self.corner_edits: dict[str, QLineEdit] = {}
        for i, (key, label) in enumerate(labels):
            row, col = divmod(i, 2)
            grid.addWidget(make_label(label, "muted"), row, col * 2)
            e = QLineEdit("0,0")
            e.setFixedWidth(120)
            self.corner_edits[key] = e
            grid.addWidget(e, row, col * 2 + 1)
        lay.addLayout(grid)
        size_row = QHBoxLayout()
        size_row.addWidget(make_label("输出宽 × 高", "muted"))
        self.pers_w = self._line_edit("600")
        self.pers_h = self._line_edit("600")
        size_row.addWidget(self.pers_w)
        size_row.addWidget(make_label("×", "muted"))
        size_row.addWidget(self.pers_h)
        size_row.addStretch(1)
        lay.addLayout(size_row)
        self.frames["perspective_manual"] = f
        self.holder.addWidget(f)

    def _stabilize_mode_height(self) -> None:
        """把各恢复模式的参数区固定为最高一项的高度，切换模式时页面不跳动。"""
        heights = []
        for i in range(self.holder.count()):
            w = self.holder.widget(i)
            if w is not None:
                w.adjustSize()
                heights.append(w.sizeHint().height())
        if heights:
            self.holder.setFixedHeight(max(heights) + 4)

    def _set_error(self, message: str) -> None:
        self.error_label.setText(message or "")
        self.error_label.setVisible(bool(message))

    def on_drop_paths(self, paths: list[str]) -> bool:
        image = first_image_path(paths)
        if not image:
            self.toast("几何恢复页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        self.image_picker.set(image)
        self.toast(f"已载入拖入图片：{Path(image).name}", "success")
        self.log(f"拖入待恢复图片：{image}")
        return True

    def _show_mode(self, *_args) -> None:
        index = self.mode_choice.currentIndex()
        key = MODE_KEYS[index] if 0 <= index < len(MODE_KEYS) else MODE_KEYS[0]
        self.holder.setCurrentWidget(self.frames[key])
        self.mode_desc_label.setText(self.MODE_DESCRIPTIONS.get(key, ""))
        self._set_error("")

    def _on_image_changed(self, path: str) -> None:
        if not path:
            self.image_picker.clear_error()
            old = self.preview.current_source()
            self.preview.clear("请选择待恢复图片")
            if old and hasattr(self.app, "clear_current_image"):
                try:
                    self.app.clear_current_image(str(old))
                except Exception:  # noqa: BLE001
                    pass
            self._set_error("")
            self._write_info("请选择输入图片", status="idle", title="等待图片")
            return
        candidate = Path(path).expanduser()
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            old = self.preview.current_source()
            self.preview.clear("图片不存在或路径无效")
            if old and hasattr(self.app, "clear_current_image"):
                try:
                    self.app.clear_current_image(str(old))
                except Exception:  # noqa: BLE001
                    pass
            return
        if not candidate.is_file():
            self.image_picker.set_error("路径不是文件")
            old = self.preview.current_source()
            self.preview.clear("路径不是文件")
            if old and hasattr(self.app, "clear_current_image"):
                try:
                    self.app.clear_current_image(str(old))
                except Exception:  # noqa: BLE001
                    pass
            return
        try:
            self.preview.set_image(str(candidate))
            self.image_picker.clear_error()
            self._set_error("")
            self._write_info(f"已载入图片：{candidate}", status="idle", title="图片已载入")
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片读取失败：{exc}")
            self.preview.clear("图片读取失败")

    def on_current_image_changed(self, path: str) -> None:
        if Path(path).exists() and self.image_picker.get() != path:
            self.image_picker.set(path)

    def _parse_corners(self) -> list[tuple[float, float]]:
        corners = []
        for key in ("top_left", "top_right", "bottom_left", "bottom_right"):
            raw = self.corner_edits[key].text().replace("，", ",")
            parts = [p for p in raw.split(",") if p.strip()]
            if len(parts) != 2:
                raise ValueError(f"{key} 格式应为 x,y")
            corners.append((parse_float(parts[0], f"{key}.x"), parse_float(parts[1], f"{key}.y")))
        return corners

    @staticmethod
    def _output_size(w_text: str, h_text: str, fallback: tuple[int, int]) -> tuple[int, int]:
        if not w_text and not h_text:
            return fallback
        return parse_int(w_text, "输出宽"), parse_int(h_text, "输出高")

    def _run(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        self._set_error("")
        src = self.image_picker.get()
        if not src or not Path(src).expanduser().exists():
            self.image_picker.set_error("请先选择输入图片")
            self._set_error("请先选择输入图片")
            self.toast("请先选择输入图片", "warning")
            return
        mode = MODE_KEYS[self.mode_choice.currentIndex()]
        verify = bool(self.auto_extract.isChecked())
        try:
            params: dict = {}
            if mode == "crop_auto":
                timeout = parse_float(self.crop_timeout.text(), "超时秒数")
                if timeout < 0:
                    raise ValueError("超时秒数不能为负")
                params = {"rotation_aware": bool(self.crop_rotation_aware.isChecked()), "timeout": timeout}
            elif mode == "scale_rotate_auto":
                timeout = parse_float(self.geo_timeout.text(), "超时秒数")
                if timeout <= 0:
                    raise ValueError("超时秒数需大于 0（建议 10 秒左右）")
                params = {"timeout": timeout, "allow_upscale": bool(self.geo_allow_upscale.isChecked())}
            elif mode == "rotation_auto":
                params = {"w": self.rot_auto_w.text().strip(), "h": self.rot_auto_h.text().strip()}
            elif mode == "perspective_auto":
                params = {"w": self.pers_auto_w.text().strip(), "h": self.pers_auto_h.text().strip()}
            elif mode == "crop_template":
                template = self.template_picker.get()
                if not template or not Path(template).expanduser().exists():
                    raise ValueError("请选择模板/裁剪图")
                params = {
                    "template": template,
                    "original": self.original_for_template.get().strip(),
                    "min_scale": parse_float(self.min_scale.text(), "minScale"),
                    "max_scale": parse_float(self.max_scale.text(), "maxScale"),
                    "search_count": parse_int(self.search_count.text(), "searchCount"),
                }
                if params["min_scale"] <= 0 or params["max_scale"] < params["min_scale"] or params["search_count"] <= 0:
                    raise ValueError("裁剪搜索参数非法：需 0 < minScale <= maxScale 且 searchCount > 0")
            elif mode == "rotate_manual":
                params = {"angle": parse_float(self.manual_angle.text(), "旋转角度"),
                          "w": self.manrot_w.text().strip(), "h": self.manrot_h.text().strip()}
            else:
                params = {"corners": self._parse_corners(),
                          "w": parse_int(self.pers_w.text(), "输出宽"),
                          "h": parse_int(self.pers_h.text(), "输出高")}
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", "error")
            return

        set_active(self.run_btn, False)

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
                    "width": int(estimate.width), "height": int(estimate.height),
                    "rotation_degrees": round(float(estimate.rotation_degrees), 3),
                    "quarter_turns": int(estimate.quarter_turns),
                    "score": round(float(estimate.score), 4),
                }
            elif mode == "rotation_auto":
                size = self._output_size(params["w"], params["h"], orig_size)
                out_img, angle = recovery.recover_rotation_auto(img, size)
                details["angle"] = angle
            elif mode == "perspective_auto":
                size = self._output_size(params["w"], params["h"], orig_size)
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
                size = self._output_size(params["w"], params["h"], orig_size)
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
            set_active(self.run_btn, True)

    def _on_done(self, data: dict) -> None:
        set_active(self.run_btn, True)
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
            self._set_error("")
        elif result is not None and not isinstance(result, dict):
            self._set_error("")
        elif isinstance(result, dict) and result.get("text") and "error" not in result:
            self._set_error("")
        elif isinstance(result, dict) and "error" in result:
            self._set_error(f"水印提取异常：{result['error']}")
        elif result is None or (isinstance(result, dict) and "error" not in result and not result.get("valid", True)):
            self._set_error(warning_text)
        else:
            self._set_error("")
        self.log(f"几何恢复完成：{mode}")
        self.toast("几何恢复完成", "success" if kind != "error" else "error")
        self.app.emit("result", "recovery", {"mode": mode, **details})

    def _on_error(self, exc: Exception, tb: str) -> None:
        set_active(self.run_btn, True)
        msg = getattr(exc, "message", str(exc))
        code = getattr(exc, "code", None)
        self._write_info(f"几何恢复失败：{msg}\n错误码：{code if code is not None else '无'}",
                         status="error", title="几何恢复失败")
        index = self.mode_choice.currentIndex()
        mode = MODE_KEYS[index] if 0 <= index < len(MODE_KEYS) else ""
        if mode == "scale_rotate_auto":
            self.result_panel.set_hint("排查建议：该模式仅支持固定帧盲水印（载荷 ≤ 58 字节），旋转需带纯色填充角；"
                                       "可增大超时秒数后重试，或换用“无原图裁切自动提取”。")
        else:
            self.result_panel.set_hint("排查建议：确认“待恢复图片”与“原图/模板”选择正确；裁剪类恢复需要提供原图。")
        self._set_error(f"几何恢复失败：{msg}")
        self.log(f"几何恢复失败：{msg}\n{tb}")
        self.toast(f"几何恢复失败：{msg}", "error")

    def _save_image(self) -> None:
        if self._last_image is None:
            self._set_error("当前没有可保存的恢复图（无原图裁剪自动恢复只输出提取结果）")
            self.toast("当前没有可保存的恢复图", "warning")
            return
        initialdir = str(self.config.get("default_output_dir", "") or "") or (self.config.recent_dir("save") or "") or str(Path.home())
        path, _ = QFileDialog.getSaveFileName(self, "保存恢复图", str(Path(initialdir) / "recovered.png"),
                                              "PNG 图片 (*.png);;JPEG 图片 (*.jpg *.jpeg)")
        if not path:
            return
        if not Path(path).suffix:
            path += ".png"
        try:
            saved = save_image_smart(self._last_image, path)
            self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"恢复图已保存：{saved}")
            self.toast("恢复图已保存", "success")
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"保存失败：{exc}")
            self.toast(f"保存失败：{exc}", "error")

    def _write_info(self, text: str, status: Optional[str] = None, title: str = "") -> None:
        self.result_panel.set_result(text)
        self.result_panel.set_status(status or "idle", title or "恢复结果")
        self.result_panel.set_details([])

    def _copy_info(self) -> None:
        text = self.info_text.toPlainText().strip()
        if not text:
            self.toast("暂无恢复详情可复制", "warning")
            return
        copy_to_clipboard(self, text)
        self.log("已复制恢复详情")
        self.toast("已复制恢复详情", "success")

    def _copy_json(self) -> None:
        if not self._last_data:
            self.toast("暂无恢复结果可复制", "warning")
            return
        copy_to_clipboard(self, json.dumps(self._last_data, ensure_ascii=False, indent=2, default=str))
        self.toast("已复制恢复结果 JSON", "success")
        self.log("已复制恢复结果 JSON")

    def _export_json(self) -> None:
        if not self._last_data:
            self.toast("暂无恢复结果可导出", "warning")
            return
        initialdir = str(self.config.get("default_output_dir", "") or "") or (self.config.recent_dir("save") or "") or str(Path.home())
        path, _ = QFileDialog.getSaveFileName(self, "导出恢复结果 JSON", str(Path(initialdir) / "recovery_result.json"),
                                              "JSON (*.json)")
        if not path:
            return
        if not Path(path).suffix:
            path += ".json"
        try:
            Path(path).write_text(json.dumps(self._last_data, ensure_ascii=False, indent=2, default=str), encoding="utf-8")
            self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"恢复结果已导出：{path}")
            self.toast("恢复结果已导出", "success")
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"导出失败：{exc}")
            self.toast(f"导出失败：{exc}", "error")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True

    def primary_action(self) -> None:
        self._run()
