"""攻击模拟页签（PySide6）：对图片施加各类攻击并输出预览，可选自动提取验证。"""

from __future__ import annotations

import json
import time
from datetime import datetime
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QAbstractItemView, QCheckBox, QComboBox, QFileDialog, QGridLayout, QHBoxLayout,
    QLabel, QLineEdit, QMessageBox, QStackedWidget, QTreeWidget,
    QTreeWidgetItem, QVBoxLayout, QWidget,
)

from .. import attack, watermark
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_columns_resizable, make_label, make_scroll_body,
    open_path_external, parse_float, parse_int, set_active,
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


def _save_attacked_image(image: Image.Image, output: str, jpeg_quality: float) -> str:
    target = Path(output).expanduser()
    if not target.suffix:
        target = target.with_suffix(".png")
    target.parent.mkdir(parents=True, exist_ok=True)
    suffix = target.suffix.lower()
    img = image
    if img.mode not in ("RGB", "RGBA", "L"):
        img = img.convert("RGBA")
    if suffix in (".jpg", ".jpeg"):
        if img.mode == "RGBA":
            bg = Image.new("RGB", img.size, (255, 255, 255))
            bg.paste(img, mask=img.getchannel("A"))
            img = bg
        img.save(str(target), quality=int(round(max(0.1, min(1.0, jpeg_quality)) * 100)))
    else:
        img.save(str(target))
    return str(target)


class AttackTab(BaseTab):
    title = "攻击模拟"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._history: list[dict] = []
        self._last_info: dict = {}
        self.original_image: Optional[Image.Image] = None
        self.param_edits: dict[str, dict[str, QLineEdit]] = {}
        self.param_frames: dict[str, QWidget] = {}
        self._build_ui()
        self._load_config()
        self._show_params()
        self._stabilize_param_height()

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

        intro = make_label("攻击模拟与鲁棒性验证", "title")
        left_col.addWidget(intro)
        sub = make_label("对当前图片模拟裁剪、缩放、亮度、遮挡、噪声、旋转、截图、补边、平铺等攻击，"
                         "并可立即提取水印确认是否存活。", "hint")
        sub.setWordWrap(True)
        left_col.addWidget(sub)

        img_card = Card("输入图片")
        self.image_picker = PathPicker(img_card, "", "open", on_change=self._on_image_changed)
        img_card.body.addWidget(self.image_picker)
        left_col.addWidget(img_card)

        cfg_card = Card("攻击类型与参数")
        top_row = QHBoxLayout()
        self.attack_choice = QComboBox()
        self.attack_choice.addItems(list(ATTACK_SPECS.keys()))
        self.attack_choice.currentIndexChanged.connect(self._on_attack_changed)
        top_row.addWidget(self.attack_choice, 1)
        top_row.addWidget(make_label("强度预设", "muted"))
        self.preset_choice = QComboBox()
        self.preset_choice.addItems(["自定义", "轻度", "中度", "重度"])
        self.preset_choice.setFixedWidth(100)
        self.preset_choice.currentIndexChanged.connect(self._apply_preset)
        top_row.addWidget(self.preset_choice)
        cfg_card.body.addLayout(top_row)
        self.params_stack = QStackedWidget()
        for label, (key, specs) in ATTACK_SPECS.items():
            frame = QWidget()
            layout = QGridLayout(frame)
            layout.setContentsMargins(0, 4, 0, 0)
            layout.setHorizontalSpacing(10)
            layout.setVerticalSpacing(6)
            self.param_frames[key] = frame
            self.param_edits[key] = {}
            for i, (pname, plabel, default) in enumerate(specs):
                row, col = divmod(i, 2)
                layout.addWidget(make_label(plabel, "muted"), row, col * 2)
                edit = QLineEdit(default)
                edit.setFixedWidth(110)
                self.param_edits[key][pname] = edit
                layout.addWidget(edit, row, col * 2 + 1)
            layout.setColumnStretch(4, 1)
            self.params_stack.addWidget(frame)
        cfg_card.body.addWidget(self.params_stack)
        left_col.addWidget(cfg_card)

        out_card = Card("输出与验证")
        self.output_picker = PathPicker(out_card, "保存为", "save",
                                        filetypes=[("PNG 图片", "*.png"), ("JPEG 图片", "*.jpg *.jpeg")])
        out_card.body.addWidget(self.output_picker)
        opts_row = QHBoxLayout()
        self.auto_extract = QCheckBox("攻击后自动提取水印验证")
        self.auto_extract.setChecked(True)
        opts_row.addWidget(self.auto_extract)
        opts_row.addSpacing(12)
        opts_row.addWidget(make_label("JPEG 质量", "muted"))
        self.jpeg_quality = QLineEdit("0.9")
        self.jpeg_quality.setFixedWidth(64)
        self.jpeg_quality.setToolTip("0.1 到 1.0，例如 0.9")
        opts_row.addWidget(self.jpeg_quality)
        opts_row.addStretch(1)
        out_card.body.addLayout(opts_row)
        act_row = QHBoxLayout()
        act_row.setSpacing(8)
        self.run_btn = make_button("执行攻击并预览", "primary", self._run_attack)
        self.copy_info_btn = make_button("复制结果信息", "secondary", self._copy_info)
        self.copy_json_btn = make_button("复制结果 JSON", "secondary", self._copy_json)
        self.open_output_btn = make_button("打开输出文件", "secondary", self._open_output_file)
        for b in (self.run_btn, self.copy_info_btn, self.copy_json_btn, self.open_output_btn):
            act_row.addWidget(b)
        act_row.addStretch(1)
        out_card.body.addLayout(act_row)
        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        out_card.body.addWidget(self.error_label)
        left_col.addWidget(out_card)
        left_col.addStretch(1)

        right_col.addWidget(make_label("攻击结果预览", "section"))
        self.preview = ImagePreview(None, min_height=260)
        self.preview.setMinimumHeight(270)
        right_col.addWidget(self.preview)
        right_col.addWidget(make_label("攻击结果", "section"))
        self.result_panel = ResultPanel(None, height=190, show_copy=False)
        self.info_text = self.result_panel.text
        self.result_panel.set_hint("选择图片与攻击类型后点击“开始攻击模拟”，这里将显示输出文件与水印验证结果。")
        right_col.addWidget(self.result_panel, 1)

        hist_card = Card("攻击历史记录")
        h_tools = QHBoxLayout()
        self.only_failed_history = QCheckBox("只看失败/异常")
        self.only_failed_history.toggled.connect(self._on_only_failed_history_toggled)
        h_tools.addWidget(self.only_failed_history)
        self.only_success_history = QCheckBox("只看成功")
        self.only_success_history.toggled.connect(self._on_only_success_history_toggled)
        h_tools.addWidget(self.only_success_history)
        self.export_history_btn = make_button("导出历史 JSON…", "secondary", self._export_history)
        self.clear_history_btn = make_button("清空历史", "secondary", self._clear_history)
        h_tools.addWidget(self.export_history_btn)
        h_tools.addWidget(self.clear_history_btn)
        h_tools.addStretch(1)
        self.history_count_label = make_label("暂无攻击记录", "muted")
        h_tools.addWidget(self.history_count_label)
        hist_card.body.addLayout(h_tools)
        self.history_tree = QTreeWidget()
        self.history_tree.setColumnCount(5)
        self.history_tree.setHeaderLabels(["时间", "攻击 / 参数", "验证状态", "提取文本 / 错误", "输出文件"])
        self.history_tree.setRootIsDecorated(False)
        self.history_tree.setAlternatingRowColors(True)
        self.history_tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.history_tree.setFixedHeight(170)
        make_columns_resizable(self.history_tree, [140, 220, 84, 240, 240])
        self.history_tree.itemDoubleClicked.connect(self._on_history_double_click)
        self.history_tree.setToolTip("双击记录：输出文件存在时打开文件，否则复制提取文本")
        hist_card.body.addWidget(self.history_tree)
        body.addWidget(hist_card)
        body.addStretch(1)

    # ------------------------------------------------------------------ 配置
    def _load_config(self) -> None:
        section = self.config.get("attack", {}) or {}
        if isinstance(section, dict):
            if section.get("jpeg_quality"):
                self.jpeg_quality.setText(str(section.get("jpeg_quality")))
            else:
                self.jpeg_quality.setText("0.9")
            self.auto_extract.setChecked(bool(section.get("auto_extract", True)))

    def on_settings_reset(self) -> None:
        self._load_config()

    def _save_config(self, verify: bool) -> None:
        self.config.update_section("attack", jpeg_quality=self.jpeg_quality.text().strip(), auto_extract=verify)
        self.config.save()

    def _set_error(self, message: str) -> None:
        self.error_label.setText(message or "")
        self.error_label.setVisible(bool(message))

    def _stabilize_param_height(self) -> None:
        """固定参数区高度为最高一项，切换攻击类型时页面不跳动。"""
        heights = []
        for i in range(self.params_stack.count()):
            w = self.params_stack.widget(i)
            if w is not None:
                w.adjustSize()
                heights.append(w.sizeHint().height())
        if heights:
            self.params_stack.setFixedHeight(max(heights) + 4)

    def on_drop_paths(self, paths: list[str]) -> bool:
        image = first_image_path(paths)
        if not image:
            self.toast("攻击模拟页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        self.image_picker.set(image)
        self.toast(f"已载入拖入图片：{Path(image).name}", "success")
        self.log(f"拖入待攻击图片：{image}")
        return True

    def _show_params(self) -> None:
        label = self.attack_choice.currentText()
        key = ATTACK_SPECS[label][0]
        self.params_stack.setCurrentWidget(self.param_frames[key])

    def _on_attack_changed(self, *_args) -> None:
        self.preset_choice.setCurrentIndex(0)
        self._show_params()

    def _apply_preset(self, *_args) -> None:
        name = self.preset_choice.currentText()
        if name == "自定义":
            return
        key = ATTACK_SPECS[self.attack_choice.currentText()][0]
        edits = self.param_edits[key]
        idx = {"轻度": 0, "中度": 1, "重度": 2}.get(name, 0)

        def setv(param: str, values: list[Any]) -> None:
            if param in edits:
                edits[param].setText(str(values[idx]))

        if key == "rotate":
            setv("angle", [5, 15, 30])
        elif key == "rotate_resize":
            setv("angle", [2, 5, 10]); setv("width", [576, 480, 384]); setv("height", [768, 640, 512])
        elif key in ("crop", "cut_screenshot"):
            r = [0.03, 0.08, 0.15][idx]
            setv("x", [r, r, r]); setv("y", [r, r, r])
            setv("w", [1 - 2 * r] * 3); setv("h", [1 - 2 * r] * 3)
        elif key == "crop_pixels":
            r = [20, 40, 80][idx]
            setv("x", [r] * 3); setv("y", [r] * 3); setv("w", [280, 240, 160]); setv("h", [280, 240, 160])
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
        self._set_error("")
        self.log(f"已应用攻击参数预设：{name}（{self.attack_choice.currentText()}）")

    def _on_image_changed(self, path: str) -> None:
        if not path:
            self.image_picker.clear_error()
            old = self.preview.current_source()
            self.preview.clear("请选择待攻击图片")
            if old and hasattr(self.app, "clear_current_image"):
                try:
                    self.app.clear_current_image(str(old))
                except Exception:  # noqa: BLE001
                    pass
            self.original_image = None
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
            self.original_image = None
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
            self.original_image = None
            return
        try:
            self.preview.set_image(str(candidate))
            self.original_image = Image.open(str(candidate))
            self.original_image.load()
            self.image_picker.clear_error()
            self._set_error("")
            if not self.output_picker.get():
                stem = candidate.stem
                self.output_picker.set(str(candidate.with_name(f"{stem}_attacked.png")))
            self._write_info(f"已载入图片：{candidate}\n尺寸：{self.original_image.width} × {self.original_image.height}",
                             status="idle", title="图片已载入")
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片读取失败：{exc}")
            self.preview.clear("图片读取失败")
            self.original_image = None
            self._write_info(f"图片读取失败：{exc}", status="error", title="图片读取失败")

    def on_current_image_changed(self, path: str) -> None:
        if Path(path).exists() and self.image_picker.get() != path:
            self.image_picker.set(path)

    def _params(self, key: str) -> dict:
        edits = self.param_edits[key]
        raw = {k: e.text().strip() for k, e in edits.items()}
        if key in ("resize", "pad_to_size", "tile_to_size"):
            return {"width": parse_int(raw["width"], "宽度"), "height": parse_int(raw["height"], "高度")}
        if key in ("crop", "cut_screenshot"):
            return {"normalized_rect": (parse_float(raw["x"], "x"), parse_float(raw["y"], "y"),
                                        parse_float(raw["w"], "w"), parse_float(raw["h"], "h")),
                    "scale": parse_float(raw["scale"], "scale")}
        if key == "crop_pixels":
            return {"pixel_rect": (parse_int(raw["x"], "x"), parse_int(raw["y"], "y"),
                                   parse_int(raw["w"], "w"), parse_int(raw["h"], "h")),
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

    # ------------------------------------------------------------------ 运行
    def _run_attack(self) -> None:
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
        label = self.attack_choice.currentText()
        key = ATTACK_SPECS[label][0]
        try:
            params = self._params(key)
            output = self.output_picker.get()
            if not output:
                initialdir = str(self.config.get("default_output_dir", "") or "") or (self.config.recent_dir("save") or "") or str(Path.home())
                output, _ = QFileDialog.getSaveFileName(self, "保存攻击结果",
                                                        str(Path(initialdir) / f"attacked_{key}.png"),
                                                        "PNG 图片 (*.png);;JPEG 图片 (*.jpg *.jpeg)")
                if not output:
                    return
                self.output_picker.set(output)
            elif Path(output).expanduser().exists():
                reply = QMessageBox.question(self, "覆盖确认", f"输出文件已存在：\n{output}\n是否覆盖？",
                                             QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                                             QMessageBox.StandardButton.No)
                if reply != QMessageBox.StandardButton.Yes:
                    return
            jpeg_quality = parse_float(self.jpeg_quality.text(), "JPEG 质量")
            if not (0.1 <= jpeg_quality <= 1.0):
                raise ValueError("JPEG 质量需在 0.1..1.0，例如 0.9")
            verify = bool(self.auto_extract.isChecked())
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", "error")
            return
        self._save_config(verify)

        def worker():
            started = time.perf_counter()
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
            saved = _save_attacked_image(result_image, output, jpeg_quality)
            verify_info = None
            if verify:
                try:
                    res = watermark.extract(saved, error_on_failure=False)
                    verify_info = res.json_dict() if res is not None else None
                except Exception as exc:  # noqa: BLE001
                    verify_info = {"error": str(exc)}
            return {"path": saved, "size": result_image.size, "key": key, "label": label,
                    "params": params, "verify": verify_info, "verify_enabled": verify,
                    "jpeg_quality": jpeg_quality, "elapsed": time.perf_counter() - started}

        set_active(self.run_btn, False)
        started = self.run_task("执行攻击模拟", worker, on_success=self._on_done,
                                on_error=self._on_error, cancelable=False)
        if not started:
            set_active(self.run_btn, True)

    def _on_error(self, exc: Exception, tb: str) -> None:
        set_active(self.run_btn, True)
        msg = getattr(exc, "message", str(exc))
        self._set_error(f"攻击模拟失败：{msg}")
        self._write_info(f"攻击模拟失败：{msg}", status="error", title="攻击模拟失败")
        self.log(f"攻击模拟失败：{msg}\n{tb}")
        self.toast(f"攻击模拟失败：{msg}", "error")

    def _on_done(self, info: dict) -> None:
        set_active(self.run_btn, True)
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
        self._set_error("")
        self._append_history(info, status)
        self.log(f"攻击模拟完成：{info['label']} -> {info['path']}（{status}）")
        self.toast(f"攻击模拟完成：{status}", "success" if status in ("验证成功", "已攻击（未验证）") else "warning")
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

    # ------------------------------------------------------------------ 历史
    def _on_only_failed_history_toggled(self, checked: bool) -> None:
        if checked and self.only_success_history.isChecked():
            self.only_success_history.blockSignals(True)
            self.only_success_history.setChecked(False)
            self.only_success_history.blockSignals(False)
        self._refresh_history_view()

    def _on_only_success_history_toggled(self, checked: bool) -> None:
        if checked and self.only_failed_history.isChecked():
            self.only_failed_history.blockSignals(True)
            self.only_failed_history.setChecked(False)
            self.only_failed_history.blockSignals(False)
        self._refresh_history_view()

    def _history_passes_filter(self, record: dict) -> bool:
        status = record.get("status")
        if self.only_failed_history.isChecked():
            return status in ("未检出", "验证异常")
        if self.only_success_history.isChecked():
            return status == "验证成功"
        return True

    def _append_history(self, info: dict, status: str) -> None:
        record = dict(info)
        record["time"] = datetime.now().strftime("%H:%M:%S")
        record["status"] = status
        self._history.append(record)
        if self._history_passes_filter(record):
            self._insert_history_row(record)
        self._update_history_count()

    def _insert_history_row(self, record: dict) -> None:
        params_text = ", ".join(f"{k}={v}" for k, v in record.get("params", {}).items())
        label = f"{record.get('label', '')} · {params_text}"
        v = record.get("verify")
        text = "（未验证）"
        if isinstance(v, dict):
            text = v.get("text") or v.get("error") or ""
        item = QTreeWidgetItem([str(record.get("time", "")), label, str(record.get("status", "")),
                                str(text), str(record.get("path", ""))])
        item.setData(0, Qt.ItemDataRole.UserRole, record)
        item.setToolTip(3, str(text))
        item.setToolTip(4, str(record.get("path", "")))
        self.history_tree.addTopLevelItem(item)
        self.history_tree.scrollToItem(item)

    def _refresh_history_view(self, *_args) -> None:
        self.history_tree.clear()
        for record in self._history:
            if not self._history_passes_filter(record):
                continue
            self._insert_history_row(record)
        self._update_history_count()

    def _update_history_count(self) -> None:
        total = len(self._history)
        if not total:
            self.history_count_label.setText("暂无攻击记录")
            return
        success = sum(1 for r in self._history if r.get("status") == "验证成功")
        failed = sum(1 for r in self._history if r.get("status") in ("未检出", "验证异常"))
        self.history_count_label.setText(f"共 {total} 次攻击 · 成功 {success} · 失败/异常 {failed}")

    def _on_history_double_click(self, item: QTreeWidgetItem, _column: int) -> None:
        rec = item.data(0, Qt.ItemDataRole.UserRole) if item is not None else None
        if isinstance(rec, dict):
            path_text = str(rec.get("path") or "")
            if path_text:
                path = Path(path_text)
                if path.exists():
                    open_path_external(path)
                    return
            v = rec.get("verify")
            text = (v.get("text") or v.get("error") or "") if isinstance(v, dict) else ""
            if text:
                copy_to_clipboard(self, str(text))
                self.toast("提取文本已复制", "success")
            return

    def _clear_history(self) -> None:
        if not self._history:
            return
        self._history.clear()
        self.history_tree.clear()
        self._update_history_count()
        self.toast("已清空攻击历史", "success")

    def _export_history(self) -> None:
        if not self._history:
            self.toast("暂无攻击历史可导出", "warning")
            return
        initialdir = str(self.config.get("default_output_dir", "") or "") or (self.config.recent_dir("save") or "") or str(Path.home())
        path, _ = QFileDialog.getSaveFileName(self, "导出攻击历史 JSON", str(Path(initialdir) / "attack_history.json"),
                                              "JSON (*.json)")
        if not path:
            return
        if not Path(path).suffix:
            path += ".json"
        try:
            Path(path).write_text(json.dumps(self._history, ensure_ascii=False, indent=2), encoding="utf-8")
            self.config.push_recent_dir(Path(path).parent, "save")
            self.log(f"攻击历史已导出：{path}")
            self.toast("攻击历史已导出", "success")
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"导出失败：{exc}")
            self.toast(f"导出失败：{exc}", "error")

    def _open_output_file(self) -> None:
        path = self._last_info.get("path") or self.output_picker.get()
        if path and Path(path).expanduser().exists():
            open_path_external(Path(path).expanduser())
        else:
            self.toast("输出文件尚不存在", "warning")

    def _copy_json(self) -> None:
        if not self._last_info:
            self.toast("暂无攻击结果可复制", "warning")
            return
        copy_to_clipboard(self, json.dumps(self._last_info, ensure_ascii=False, indent=2))
        self.toast("已复制攻击结果 JSON", "success")
        self.log("已复制攻击结果 JSON")

    def _copy_info(self) -> None:
        copy_to_clipboard(self, self.info_text.toPlainText())
        self.log("已复制攻击结果信息")

    def _write_info(self, text: str, status: Optional[str] = None, title: str = "") -> None:
        self.result_panel.set_result(text)
        self.result_panel.set_status(status or "idle", title or "攻击结果")
        self.result_panel.set_details([])

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True

    def primary_action(self) -> None:
        self._run_attack()
