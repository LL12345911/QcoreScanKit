"""生成水印页签：默认载体 / 已有图片载体、容量校验、结果预览与代码导出。"""

from __future__ import annotations

import time
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (
    QButtonGroup, QCheckBox, QComboBox, QFileDialog, QGroupBox, QHBoxLayout, QLabel,
    QMessageBox, QRadioButton, QSizePolicy, QSlider, QSpinBox, QVBoxLayout, QWidget,
)

from .. import blind, watermark
from .._image import load_image
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_label, make_scroll_body, make_text_edit,
    open_path_external, parse_float, parse_int, parse_size, q, save_image_smart, set_active,
)
from ..errors import BlindWatermarkOptions
from ..watermark import WatermarkLayer, WatermarkOptions

SAMPLE_JSON = ('{"schema":"qcore.watermark","version":1,"traceId":"202612260001",'
               '"uploadTime":"2026-12-26T12:00:00+08:00","folder":"uploads/2026/12",'
               '"app":"QcoreScanKitDemo","note":"水印元数据示例"}')

SIZE_PRESETS = ["600 x 600", "800 x 800", "1080 x 1920", "1920 x 1080", "1200 x 1200",
                "2000 x 2000", "自定义"]


class GenerateTab(BaseTab):
    title = "生成水印"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._last_info: dict[str, Any] = {}
        self._updating = False
        self._auto_output_path = ""
        self._build_ui()
        self._apply_config()
        self._sync_source()
        self._sync_payload_kind()
        self._update_capacity()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        self.body = body
        top = Card("载体图片")
        self.carrier_card = top
        row = QHBoxLayout()
        row.setSpacing(16)
        left = QVBoxLayout()
        left.setSpacing(10)

        mode_row = QHBoxLayout()
        self.blank_radio = QRadioButton("生成默认载体")
        self.custom_radio = QRadioButton("使用已有图片作为载体")
        self.mode_group = QButtonGroup(self)
        self.mode_group.addButton(self.blank_radio, 0)
        self.mode_group.addButton(self.custom_radio, 1)
        self.blank_radio.setChecked(True)
        self.mode_group.buttonToggled.connect(self._on_source_mode_toggled)
        mode_row.addWidget(self.blank_radio)
        mode_row.addWidget(self.custom_radio)
        mode_row.addStretch(1)
        left.addLayout(mode_row)

        self.carrier_picker = PathPicker(self, "载体图片", mode="open",
                                         on_change=self._on_carrier_changed,
                                         placeholder="选择已有图片，或直接拖拽图片到窗口/此处",
                                         accept_drops=True, drop_kind="image")
        self.carrier_picker.setMinimumWidth(360)
        left.addWidget(self.carrier_picker)

        size_box = QGroupBox("默认载体尺寸")
        self.size_box = size_box
        size_layout = QVBoxLayout(size_box)
        row_preset = QHBoxLayout()
        row_preset.addWidget(make_label("尺寸预设", "muted"))
        self.size_preset = QComboBox()
        self.size_preset.addItems(SIZE_PRESETS)
        self.size_preset.currentTextChanged.connect(self._on_preset)
        row_preset.addWidget(self.size_preset, 1)
        size_layout.addLayout(row_preset)
        row_wh = QHBoxLayout()
        row_wh.addWidget(make_label("宽", "muted"))
        self.width_spin = QSpinBox()
        self.width_spin.setRange(16, 20000)
        self.width_spin.setValue(600)
        self.width_spin.setSuffix(" px")
        self.width_spin.valueChanged.connect(self._on_size_spin_changed)
        row_wh.addWidget(self.width_spin)
        row_wh.addWidget(make_label("高", "muted"))
        self.height_spin = QSpinBox()
        self.height_spin.setRange(16, 20000)
        self.height_spin.setValue(600)
        self.height_spin.setSuffix(" px")
        self.height_spin.valueChanged.connect(self._on_size_spin_changed)
        row_wh.addWidget(self.height_spin)
        row_wh.addStretch(1)
        size_layout.addLayout(row_wh)
        left.addWidget(size_box)
        left.addStretch(1)

        right = QVBoxLayout()
        self.preview = ImagePreview(self, min_height=230)
        self.preview.setMinimumWidth(320)
        right.addWidget(self.preview)
        row.addLayout(left, 3)
        row.addLayout(right, 2)
        top.body.addLayout(row)
        body.addWidget(top)

        # 载荷与算法
        self.payload_card = Card("水印载荷与算法")
        payload_body = self.payload_card.body
        kind_row = QHBoxLayout()
        kind_row.setSpacing(10)
        kind_row.addWidget(make_label("水印载荷类型", "muted"))
        self.payload_kind = QComboBox()
        self.payload_kind.addItems([
            "文本 / 元数据 JSON（固定帧或扩展水印）",
            "水印图片（自由水印，按灰度 >128 取比特）",
            "二进制文件（自由水印，按原始字节展开比特）",
        ])
        self.payload_kind.setMinimumWidth(320)
        self.payload_kind.currentIndexChanged.connect(self._on_payload_kind_changed)
        kind_row.addWidget(self.payload_kind, 1)
        payload_body.addLayout(kind_row)

        payload_head = QHBoxLayout()
        payload_head.addWidget(make_label("水印文本 / 元数据 JSON", "section"))
        payload_head.addStretch(1)
        self.load_file_btn = make_button("从文本文件载入", "ghost", self._load_payload_file)
        self.sample_btn = make_button("插入示例 JSON", "ghost", self._insert_json)
        self.clear_payload_btn = make_button("清空", "ghost", self._clear_payload)
        self.reset_payload_btn = make_button("重置默认", "ghost", self._reset_payload)
        for btn in (self.load_file_btn, self.sample_btn, self.clear_payload_btn, self.reset_payload_btn):
            payload_head.addWidget(btn)
        self.payload_head_widget = QWidget()
        payload_head_layout = QVBoxLayout(self.payload_head_widget)
        payload_head_layout.setContentsMargins(0, 0, 0, 0)
        payload_head_layout.addLayout(payload_head)
        payload_body.addWidget(self.payload_head_widget)
        self.payload_text = make_text_edit("输入水印文本或 JSON 元数据…")
        self.payload_text.setMinimumHeight(96)
        self.payload_text.setMaximumHeight(170)
        self.payload_text.textChanged.connect(self._schedule_capacity)
        payload_body.addWidget(self.payload_text)

        # 自由水印：水印图片
        self.free_image_page = QWidget()
        free_image_layout = QVBoxLayout(self.free_image_page)
        free_image_layout.setContentsMargins(0, 4, 0, 0)
        free_image_layout.setSpacing(4)
        free_image_layout.addWidget(make_label("水印图片（灰度 >128 记为 1，透明区域按白底）", "section"))
        self.free_wm_picker = PathPicker(self, "水印图片", mode="open",
                                         on_change=lambda *_: self._schedule_capacity(),
                                         placeholder="选择任意图片作为自由水印载荷，或直接拖拽图片到此处",
                                         accept_drops=True, drop_kind="image")
        free_image_layout.addWidget(self.free_wm_picker)
        self.free_image_info_label = make_label("水印比特数 = 水印图片宽 × 高，必须严格小于载体 4×4 分块数", "hint")
        self.free_image_info_label.setWordWrap(True)
        free_image_layout.addWidget(self.free_image_info_label)
        payload_body.addWidget(self.free_image_page)

        # 自由水印：二进制文件
        self.free_binary_page = QWidget()
        free_binary_layout = QVBoxLayout(self.free_binary_page)
        free_binary_layout.setContentsMargins(0, 4, 0, 0)
        free_binary_layout.setSpacing(4)
        free_binary_layout.addWidget(make_label("二进制数据文件（任意格式，按字节高位在前展开为 0/1 比特）", "section"))
        self.free_binary_picker = PathPicker(self, "二进制数据文件", mode="open",
                                             on_change=lambda *_: self._schedule_capacity(),
                                             placeholder="选择任意 .bin / .dat / 文档等二进制文件，或直接拖拽到此处",
                                             accept_drops=True, drop_kind="any")
        free_binary_layout.addWidget(self.free_binary_picker)
        self.free_binary_info_label = make_label("水印比特数 = 文件字节数 × 8，必须严格小于载体 4×4 分块数；提取时 bitCount 会自动填入", "hint")
        self.free_binary_info_label.setWordWrap(True)
        free_binary_layout.addWidget(self.free_binary_info_label)
        payload_body.addWidget(self.free_binary_page)

        self.capacity_label = QLabel("")
        self.capacity_label.setWordWrap(True)
        setattr(self.capacity_label, "_role", "muted")
        self.capacity_label.setObjectName("muted")
        payload_body.addWidget(self.capacity_label)
        self.algo_desc_label = QLabel("")
        self.algo_desc_label.setObjectName("hint")
        self.algo_desc_label.setWordWrap(True)
        payload_body.addWidget(self.algo_desc_label)

        self.text_options_widget = QWidget()
        text_options_layout = QVBoxLayout(self.text_options_widget)
        text_options_layout.setContentsMargins(0, 0, 0, 0)
        text_options_layout.setSpacing(8)
        opt_row = QHBoxLayout()
        opt_row.setSpacing(12)
        opt_row.addWidget(make_label("算法", "muted"))
        self.algorithm = QComboBox()
        self.algorithm.addItem("自动：按载荷长度选择算法")
        self.algorithm.addItem("标准 DCT：载荷上限 158 字节，适合短文本")
        self.algorithm.addItem("抗攻击盲水印：容量更大，适合 JSON/元数据与抗攻击场景")
        self.algorithm.setMinimumWidth(280)
        self.algorithm.currentIndexChanged.connect(self._schedule_capacity)
        opt_row.addWidget(self.algorithm, 2)
        opt_row.addWidget(make_label("强度", "muted"))
        self.strength_spin = QSpinBox()
        self.strength_spin.setRange(8, 64)
        self.strength_spin.setValue(24)
        self.strength_spin.setSingleStep(1)
        self.strength_spin.valueChanged.connect(self._on_strength_spin)
        opt_row.addWidget(self.strength_spin)
        self.strength_slider = QSlider(Qt.Orientation.Horizontal)
        self.strength_slider.setRange(8, 64)
        self.strength_slider.setValue(24)
        self.strength_slider.setMinimumWidth(120)
        self.strength_slider.valueChanged.connect(self._on_strength_slider)
        opt_row.addWidget(self.strength_slider, 1)
        self.luma_only = QCheckBox("仅嵌入亮度分量")
        self.luma_only.toggled.connect(lambda _c: self._update_capacity())
        opt_row.addWidget(self.luma_only)
        text_options_layout.addLayout(opt_row)

        adv_row = QHBoxLayout()
        adv_row.setSpacing(14)
        adv_row.addWidget(make_label("高级开关", "muted"))
        self.adaptive_cb = QCheckBox("adaptiveStrength")
        self.texture_vis_cb = QCheckBox("textureVisibility")
        self.frame_ecc_cb = QCheckBox("frameEcc（固定帧≤44字节）")
        self.saturation_cb = QCheckBox("saturationHeadroom")
        self.highlight_cb = QCheckBox("highlightHeadroom")
        self.downscale_cb = QCheckBox("downscaleRobust")
        self.dual_layer_cb = QCheckBox("叠加双层（标准 DCT + 盲水印，均使用当前载荷）")
        self.dual_layer_cb.setToolTip("调用 watermark.embed_layers，同图同时嵌入 DCT 层与抗攻击盲水印层；载荷需≤58 字节")
        for cb in (self.adaptive_cb, self.texture_vis_cb, self.frame_ecc_cb,
                   self.saturation_cb, self.highlight_cb, self.downscale_cb):
            cb.toggled.connect(lambda _c: self._update_capacity())
        for cb in (self.adaptive_cb, self.texture_vis_cb, self.frame_ecc_cb):
            adv_row.addWidget(cb)
        adv_row.addStretch(1)
        text_options_layout.addLayout(adv_row)
        adv_row2 = QHBoxLayout()
        adv_row2.setSpacing(14)
        adv_row2.addWidget(make_label(" ", "muted"))
        for cb in (self.saturation_cb, self.highlight_cb, self.downscale_cb):
            adv_row2.addWidget(cb)
        adv_row2.addStretch(1)
        text_options_layout.addLayout(adv_row2)
        dual_row = QHBoxLayout()
        dual_row.addWidget(self.dual_layer_cb)
        dual_row.addStretch(1)
        self.dual_layer_cb.toggled.connect(lambda _c: self._update_capacity())
        text_options_layout.addLayout(dual_row)
        payload_body.addWidget(self.text_options_widget)

        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        payload_body.addWidget(self.error_label)
        body.addWidget(self.payload_card)

        # 输出
        self.output_card = Card("输出与操作")
        self.output_picker = PathPicker(self, "输出图片路径", mode="save", on_change=self._on_output_changed,
                                        placeholder="例如 /Users/you/Desktop/watermarked.png")
        self.output_card.body.addWidget(self.output_picker)
        btns = QHBoxLayout()
        btns.setSpacing(8)
        self.run_btn = make_button("生成并保存", "primary", self._run_generate)
        self.copy_py_btn = make_button("复制 Python 代码", "secondary", self._copy_python)
        self.copy_cli_btn = make_button("复制 CLI 命令", "secondary", self._copy_cli)
        self.open_dir_btn = make_button("打开输出目录", "secondary", self._open_output_dir)
        self.open_file_btn = make_button("打开输出文件", "secondary", self._open_output_file)
        for btn in (self.run_btn, self.copy_py_btn, self.copy_cli_btn, self.open_dir_btn, self.open_file_btn):
            btns.addWidget(btn)
        btns.addStretch(1)
        self.output_card.body.addLayout(btns)
        body.addWidget(self.output_card)

        # 结果
        result_row = QHBoxLayout()
        result_row.setSpacing(12)
        self.result_panel = ResultPanel(self, height=150, copy_text="复制结果摘要",
                                        placeholder="生成结果摘要将显示在这里")
        result_row.addWidget(self.result_panel, 1)
        self.result_preview = ImagePreview(self, min_height=190)
        self.result_preview.setMinimumWidth(280)
        self.result_preview.setMaximumHeight(250)
        result_row.addWidget(self.result_preview, 1)
        body.addLayout(result_row)

    # ------------------------------------------------------------------ 配置
    def _apply_config(self) -> None:
        section = self.config.section("generate") or {}
        self._updating = True
        try:
            mode = section.get("source_mode", "blank")
            (self.custom_radio if mode == "custom" else self.blank_radio).setChecked(True)
            self.width_spin.setValue(int(str(section.get("width", "600"))))
            self.height_spin.setValue(int(str(section.get("height", "600"))))
            self.strength_spin.setValue(int(float(str(section.get("strength", "24")))))
            self.algorithm.setCurrentIndex(int(section.get("algorithm", 0)))
            self.luma_only.setChecked(bool(section.get("luma_only", False)))
            self.adaptive_cb.setChecked(bool(section.get("adaptive_strength", False)))
            self.texture_vis_cb.setChecked(bool(section.get("texture_visibility", False)))
            self.frame_ecc_cb.setChecked(bool(section.get("frame_ecc", False)))
            self.saturation_cb.setChecked(bool(section.get("saturation_headroom", False)))
            self.highlight_cb.setChecked(bool(section.get("highlight_headroom", False)))
            self.downscale_cb.setChecked(bool(section.get("downscale_robust", False)))
            self.dual_layer_cb.setChecked(bool(section.get("dual_layer", False)))
            kind = int(section.get("payload_kind", 0))
            if 0 <= kind < self.payload_kind.count():
                self.payload_kind.setCurrentIndex(kind)
            preset = str(section.get("size_preset", "600 x 600"))
            idx = self.size_preset.findText(preset)
            self.size_preset.setCurrentIndex(idx if idx >= 0 else 0)
            if preset == "自定义":
                self.size_preset.currentTextChanged.disconnect(self._on_preset)
                self.size_preset.blockSignals(True)
            self.size_preset.blockSignals(False)
            if preset == "自定义":
                try:
                    self.size_preset.currentTextChanged.connect(self._on_preset)
                except Exception:  # noqa: BLE001
                    pass
            self.payload_text.setPlainText("QcoreScanKit-水印")
            self.output_picker.set(self._default_output_path(), notify=False)
            self._auto_output_path = self.output_picker.get()
        except Exception:  # noqa: BLE001
            pass
        finally:
            self._updating = False

    def _save_config(self) -> None:
        section = self.config.section("generate") or {}
        section.update({
            "source_mode": "custom" if self.custom_radio.isChecked() else "blank",
            "width": str(self.width_spin.value()),
            "height": str(self.height_spin.value()),
            "size_preset": self.size_preset.currentText(),
            "strength": str(self.strength_spin.value()),
            "algorithm": self.algorithm.currentIndex(),
            "luma_only": self.luma_only.isChecked(),
            "adaptive_strength": self.adaptive_cb.isChecked(),
            "texture_visibility": self.texture_vis_cb.isChecked(),
            "frame_ecc": self.frame_ecc_cb.isChecked(),
            "saturation_headroom": self.saturation_cb.isChecked(),
            "highlight_headroom": self.highlight_cb.isChecked(),
            "downscale_robust": self.downscale_cb.isChecked(),
            "dual_layer": self.dual_layer_cb.isChecked(),
            "payload_kind": int(self.payload_kind.currentIndex()),
        })
        self.config.set("generate", section)

    def on_close(self) -> None:
        self._save_config()

    def on_settings_reset(self) -> None:
        self._apply_config()
        self._sync_source()
        self._sync_payload_kind()
        self._update_capacity()

    def _output_dir(self) -> Path:
        configured = str(self.config.get("default_output_dir", "") or "").strip()
        if configured:
            return Path(configured).expanduser()
        recent = self.config.recent_dir("save") if hasattr(self.config, "recent_dir") else ""
        if recent:
            return Path(recent)
        return Path.home() / "QcoreToolkitOutput"

    def _default_output_path(self) -> str:
        return str(self._output_dir() / "watermarked.png")

    def _on_strength_spin(self, value: int) -> None:
        if self.strength_slider.value() != value:
            self.strength_slider.blockSignals(True)
            self.strength_slider.setValue(int(value))
            self.strength_slider.blockSignals(False)

    def _on_strength_slider(self, value: int) -> None:
        if self.strength_spin.value() != value:
            self.strength_spin.blockSignals(True)
            self.strength_spin.setValue(int(value))
            self.strength_spin.blockSignals(False)

    # ------------------------------------------------------------------ 尺寸与来源
    def _on_preset(self, text: str) -> None:
        if self._updating or text == "自定义":
            return
        value = text.replace(" ", "")
        if "x" in value:
            try:
                w, h = parse_size(value)
            except Exception:  # noqa: BLE001
                return
            self._updating = True
            try:
                self.width_spin.setValue(w)
                self.height_spin.setValue(h)
            finally:
                self._updating = False
            self._update_capacity()

    def _on_size_spin_changed(self, _value: int) -> None:
        if self._updating:
            return
        self._updating = True
        try:
            idx = self.size_preset.findText(f"{self.width_spin.value()} x {self.height_spin.value()}")
            if idx >= 0:
                self.size_preset.setCurrentIndex(idx)
            else:
                self.size_preset.setCurrentText("自定义")
        finally:
            self._updating = False
        self._update_capacity()

    def _on_source_mode_toggled(self, button: Any, checked: bool) -> None:
        """切换默认载体 / 已有图片载体时同步控件状态、预览、容量与校验。"""
        if not checked or self._updating:
            return
        self._sync_source()
        self._save_config()

    def _sync_source(self) -> None:
        custom = self.custom_radio.isChecked()
        set_active(self.carrier_picker, custom)
        set_active(self.size_box, not custom)
        old_source = self.preview.current_source()
        if custom:
            path = self.carrier_picker.get()
            if path and Path(path).exists():
                self._on_carrier_changed(path)
            else:
                self.preview.clear("请选择载体图片")
                self._clear_current_if_source(old_source)
        else:
            self.preview.clear(f"默认空白载体\n{self.width_spin.value()} × {self.height_spin.value()} 像素")
            self._clear_current_if_source(old_source)
        self._update_capacity()

    def _clear_current_if_source(self, source: Any) -> None:
        if source and hasattr(self.app, "clear_current_image"):
            try:
                self.app.clear_current_image(str(source))
            except Exception:  # noqa: BLE001
                pass

    def _on_carrier_changed(self, path: str) -> None:
        if self.custom_radio.isChecked():
            if path and Path(path).exists():
                try:
                    self.preview.set_image(path)
                except Exception as exc:  # noqa: BLE001
                    self.preview.clear(f"预览失败：{exc}")
                stem = Path(path).stem + "_watermarked.png"
                current = self.output_picker.get()
                if not current or current == self._auto_output_path or Path(current).parent == Path(path).parent:
                    new_path = str(Path(path).with_name(stem))
                    self.output_picker.set(new_path, notify=False)
                    self._auto_output_path = new_path
                if self.app is not None:
                    try:
                        self.app.set_current_image(path)
                    except Exception:  # noqa: BLE001
                        pass
            elif path:
                old = self.preview.current_source()
                self.preview.clear("图片不存在或路径无效")
                if old and hasattr(self.app, "clear_current_image"):
                    try:
                        self.app.clear_current_image(str(old))
                    except Exception:  # noqa: BLE001
                        pass
            else:
                old = self.preview.current_source()
                self.preview.clear("请选择载体图片")
                if old and hasattr(self.app, "clear_current_image"):
                    try:
                        self.app.clear_current_image(str(old))
                    except Exception:  # noqa: BLE001
                        pass
        self._update_capacity()

    def on_drop_paths(self, paths: list[str]) -> bool:
        if self._payload_kind() == 1:
            image = first_image_path(paths)
            if not image:
                self.toast("水印图片模式仅支持拖入图片文件", "warning")
                return False
            self.free_wm_picker.set(image)
            self._update_capacity()
            self.toast(f"已将拖入图片设为水印图片：{Path(image).name}", "success")
            self.log(f"拖入水印图片：{image}")
            return True
        image = first_image_path(paths)
        if not image:
            self.toast("生成页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        self.custom_radio.setChecked(True)
        self._sync_source()
        self.carrier_picker.set(image)
        self.toast(f"已将拖入图片设为载体：{Path(image).name}", "success")
        self.log(f"拖入载体图片：{image}")
        return True

    def on_current_image_changed(self, path: str) -> None:
        # 仅当没有选择自定义载体时，同步当前图片方便快速使用；不强制切换来源
        if not self.carrier_picker.get() and self.custom_radio.isChecked() and path:
            self.carrier_picker.set(path)

    # ------------------------------------------------------------------ 载荷与校验
    def _payload(self) -> str:
        return self.payload_text.toPlainText()

    def _payload_kind(self) -> int:
        """返回水印载荷类型：0 文本/JSON，1 水印图片，2 二进制文件。"""
        return int(self.payload_kind.currentIndex())

    def _on_payload_kind_changed(self, _index: int) -> None:
        self._sync_payload_kind()
        if not self._updating:
            self._update_capacity()

    def _sync_payload_kind(self) -> None:
        """按载荷类型显隐文本/水印图片/二进制输入区，并同步提取页参数提示。"""
        kind = self._payload_kind()
        text_mode = kind == 0
        for widget in (self.payload_head_widget, self.payload_text, self.algo_desc_label,
                       self.text_options_widget):
            set_active(widget, text_mode)
        set_active(self.free_image_page, kind == 1)
        set_active(self.free_binary_page, kind == 2)

    @staticmethod
    def _free_capacity_bits(width: int, height: int) -> int:
        """自由水印最多可嵌入的比特数（严格小于 4×4 分块数）。"""
        return max(blind._block_count_for_size(width, height) - 1, 0)  # noqa: SLF001

    def _free_blind_options(self) -> BlindWatermarkOptions:
        """将生成页强度与画质开关映射为自由水印选项，默认值保持与盲水印页一致。"""
        strength = float(self.strength_spin.value())
        if not (8.0 <= strength <= 64.0):
            raise ValueError("强度 strength 需在 8..64 之间")
        return BlindWatermarkOptions(
            d1=strength * 1.5, d2=strength * (5.0 / 6.0),
            password_image=1, password_watermark=1, fast_mode=False,
            luma_only=bool(self.luma_only.isChecked()),
            adaptive_strength=bool(self.adaptive_cb.isChecked()),
            visibility_optimized=False,
            texture_visibility=bool(self.texture_vis_cb.isChecked()),
            frame_ecc=False,
            saturation_headroom=bool(self.saturation_cb.isChecked()),
            highlight_headroom=bool(self.highlight_cb.isChecked()),
            downscale_robust=bool(self.downscale_cb.isChecked()),
        )

    def _free_payload_info(self) -> tuple[int, int, tuple[int, int]]:
        """校验并返回自由水印载荷信息：(kind, 比特数, 水印图片尺寸或 (0,0))。"""
        kind = self._payload_kind()
        if kind == 1:
            path = self.free_wm_picker.get()
            if not path or not Path(path).exists():
                raise ValueError("请选择有效的水印图片")
            with Image.open(path) as wm:
                wm_w, wm_h = wm.width, wm.height
            bits = int(wm_w * wm_h)
            if bits <= 0:
                raise ValueError("水印图片尺寸无效")
            return kind, bits, (wm_w, wm_h)
        if kind == 2:
            path = self.free_binary_picker.get()
            if not path or not Path(path).exists():
                raise ValueError("请选择有效的二进制数据文件")
            size = Path(path).stat().st_size
            if size <= 0:
                raise ValueError("二进制数据文件为空")
            return kind, int(size * 8), (0, 0)
        raise ValueError("当前不是自由水印载荷类型")

    def _current_size(self) -> tuple[int, int]:
        if self.custom_radio.isChecked():
            path = self.carrier_picker.get()
            if not path:
                raise ValueError("请选择载体图片")
            with Image.open(path) as img:
                return img.width, img.height
        return int(self.width_spin.value()), int(self.height_spin.value())

    def _schedule_capacity(self, *_args) -> None:
        QTimer.singleShot(0, self._update_capacity)

    def _resolved_algorithm(self, payload: str) -> int:
        mode = self.algorithm.currentIndex()
        if mode == 0:
            return 1 if len(payload.encode("utf-8")) > watermark.MAX_PAYLOAD_BYTES else 0
        return 1 if mode == 2 else 0

    def _build_options(self, payload: str) -> WatermarkOptions:
        strength = float(self.strength_spin.value())
        if not (8.0 <= strength <= 64.0):
            raise ValueError("强度 strength 需在 8..64 之间")
        return WatermarkOptions(
            strength=strength, algorithm=self._resolved_algorithm(payload),
            luma_only=bool(self.luma_only.isChecked()),
            adaptive_strength=bool(self.adaptive_cb.isChecked()),
            texture_visibility=bool(self.texture_vis_cb.isChecked()),
            frame_ecc=bool(self.frame_ecc_cb.isChecked()),
            saturation_headroom=bool(self.saturation_cb.isChecked()),
            highlight_headroom=bool(self.highlight_cb.isChecked()),
            downscale_robust=bool(self.downscale_cb.isChecked()),
        )

    def _update_capacity(self) -> None:
        kind = self._payload_kind()
        if kind != 0:
            try:
                _, bits, wm_size = self._free_payload_info()
                if kind == 1:
                    self.free_image_info_label.setText(
                        f"水印图片：{wm_size[0]} × {wm_size[1]}（需要 {bits} 比特）；"
                        "必须严格小于载体的 4×4 分块数"
                    )
                else:
                    path = self.free_binary_picker.get()
                    size = Path(path).stat().st_size if path and Path(path).exists() else 0
                    self.free_binary_info_label.setText(
                        f"二进制文件：{size} 字节（需要 {bits} 比特）；提取时 bitCount 会自动填入 {bits}"
                    )
                if self.custom_radio.isChecked() and not self.carrier_picker.get():
                    self.capacity_label.setText(f"自由水印载荷需要 {bits} 比特；请选择载体图片查看容量")
                    return
                w, h = self._current_size()
                capacity = self._free_capacity_bits(w, h)
                mode_name = "水印图片" if kind == 1 else "二进制文件"
                status = "可嵌入" if bits <= capacity else f"超出容量 {bits - capacity} 比特"
                self.capacity_label.setText(
                    f"自由水印（{mode_name}）：需要 {bits} 比特   载体：{w}×{h}   "
                    f"最多可嵌入：{capacity} 比特（严格小于 4×4 分块数）   {status}"
                )
                self.algo_desc_label.setText("")
            except Exception as exc:  # noqa: BLE001
                self.capacity_label.setText(f"自由水印容量信息暂不可用：{exc}")
            finally:
                self._refresh_validation()
            return

        try:
            payload = self._payload()
            size = len(payload.encode("utf-8"))
            mode = self.algorithm.currentIndex()
            algo_text = {
                0: "自动：按载荷长度选择算法",
                1: f"标准 DCT：载荷上限 {watermark.MAX_PAYLOAD_BYTES} 字节，适合短文本",
                2: "抗攻击盲水印：容量更大，适合 JSON/元数据与抗攻击场景",
            }.get(mode, "")
            self.algo_desc_label.setText(algo_text)
            if self.custom_radio.isChecked() and not self.carrier_picker.get():
                self.capacity_label.setText(f"当前载荷：{size} 字节（UTF-8）；请选择载体图片查看容量")
                self.capacity_label.setObjectName("muted")
                return
            w, h = self._current_size()
            ext_max = watermark.extended_max_payload_bytes(w, h)
            rec = watermark.recommended_payload_capacity(w, h)
            dct_max = watermark.MAX_PAYLOAD_BYTES
            self.capacity_label.setText(
                f"当前载荷：{size} 字节（UTF-8）   载体：{w}×{h}   "
                f"DCT 最大：{dct_max} 字节   盲水印扩展最大：{ext_max} 字节   推荐容量：{rec} 字节"
            )
            self.capacity_label.setObjectName("muted")
            if mode == 0 and payload:
                resolved = self._resolved_algorithm(payload)
                self.algo_desc_label.setText(
                    f"{algo_text}；按当前载荷将使用：{'抗攻击盲水印' if resolved == 1 else '标准 DCT'}"
                )
        except Exception as exc:  # noqa: BLE001
            self.capacity_label.setText(f"容量信息暂不可用：{exc}")
        finally:
            self._refresh_validation()

    def _refresh_validation(self) -> bool:
        errors: list[str] = []
        kind = self._payload_kind()
        if kind == 0:
            payload = self._payload()
            if not payload:
                errors.append("请输入水印文本或元数据")
            else:
                size = len(payload.encode("utf-8"))
                mode = self.algorithm.currentIndex()
                resolved = self._resolved_algorithm(payload)
                if self.dual_layer_cb.isChecked() and size > watermark.MAX_PAYLOAD_BYTES:
                    errors.append(f"叠加双层要求载荷不超过 {watermark.MAX_PAYLOAD_BYTES} 字节（当前 {size} 字节）")
                if self.frame_ecc_cb.isChecked() and resolved == 1 and watermark.MAX_PAYLOAD_BYTES >= size > 44:
                    errors.append("开启 frameEcc 帧纠错时，盲水印固定帧载荷最多 44 字节；请缩短载荷或关闭 frameEcc")
                if mode == 1 and size > watermark.MAX_PAYLOAD_BYTES:
                    errors.append(f"载荷超过标准 DCT 上限：当前 {size} 字节，上限 {watermark.MAX_PAYLOAD_BYTES} 字节；请缩短内容或改用抗攻击盲水印")
                if mode == 2 or (mode == 0 and resolved == 1):
                    try:
                        if self.custom_radio.isChecked() and not self.carrier_picker.get():
                            errors.append("请选择载体图片")
                        else:
                            w, h = self._current_size()
                            ext_max = watermark.extended_max_payload_bytes(w, h)
                            if ext_max > 0 and size > ext_max:
                                errors.append(f"载荷超过当前图片盲水印容量：当前 {size} 字节，上限 {ext_max} 字节；请缩短内容或换用更大图片")
                    except Exception:  # noqa: BLE001
                        pass
        else:
            try:
                _, bits, _ = self._free_payload_info()
                if self.custom_radio.isChecked() and not self.carrier_picker.get():
                    errors.append("请选择载体图片")
                else:
                    if not (self.custom_radio.isChecked() and not Path(self.carrier_picker.get()).exists()):
                        w, h = self._current_size()
                        capacity = self._free_capacity_bits(w, h)
                        if bits > capacity:
                            errors.append(
                                f"自由水印载荷需要 {bits} 比特，当前载体 {w}×{h} 最多可嵌入 {capacity} 比特"
                                "（严格小于 4×4 分块数）；请换用更大载体或减小水印数据"
                            )
            except Exception as exc:  # noqa: BLE001
                errors.append(str(exc))
        if self.custom_radio.isChecked():
            carrier = self.carrier_picker.get()
            if not carrier:
                if "请选择载体图片" not in errors:
                    errors.append("请选择载体图片")
            elif not Path(carrier).exists():
                errors.append("载体图片不存在")
        else:
            if self.width_spin.value() <= 0 or self.height_spin.value() <= 0:
                errors.append("载体尺寸必须大于 0")
        message = errors[0] if errors else ""
        self.error_label.setText(message)
        self.error_label.setVisible(bool(message))
        set_active(self.run_btn, not self.app.busy)
        return not errors

    # ------------------------------------------------------------------ 载荷操作
    def _load_payload_file(self) -> None:
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("text") or ""
        path, _ = QFileDialog.getOpenFileName(self, "选择文本/JSON 文件", initial or str(Path.home()),
                                              "文本文件 (*.txt *.json);;所有文件 (*)")
        if not path:
            return
        try:
            text = Path(path).read_text(encoding="utf-8")
            self.payload_text.setPlainText(text)
            self._update_capacity()
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "text")
            self.toast("已载入载荷文件", "success")
        except Exception as exc:  # noqa: BLE001
            self.error_label.setText(f"读取失败：{exc}")
            self.error_label.setVisible(True)
            self.toast("读取载荷文件失败", "error")

    def _insert_json(self) -> None:
        if self._payload().strip():
            answer = QMessageBox.question(self, "替换确认", "当前载荷不为空，是否替换为示例 JSON？",
                                          QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No)
            if answer != QMessageBox.StandardButton.Yes:
                return
        self.payload_text.setPlainText(SAMPLE_JSON)
        self._update_capacity()

    def _clear_payload(self) -> None:
        self.payload_text.clear()
        self._update_capacity()

    def _reset_payload(self) -> None:
        self.payload_text.setPlainText("QcoreScanKit-水印")
        self._update_capacity()

    # ------------------------------------------------------------------ 输出路径
    def _on_output_changed(self, _path: str) -> None:
        pass

    def _ensure_output_path(self) -> str:
        path = self.output_picker.get()
        if not path:
            path = self._default_output_path()
        if not Path(path).suffix:
            path += ".png"
        self.output_picker.set(path, notify=False)
        return path

    # ------------------------------------------------------------------ 生成
    def primary_action(self) -> None:
        self._run_generate()

    def _run_generate(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        if not self._refresh_validation():
            self.toast(self.error_label.text() or "参数不正确", "error")
            return
        payload = self._payload()
        kind = self._payload_kind()
        strength_value = float(self.strength_spin.value())
        try:
            opts = self._build_options(payload) if kind == 0 else None
            free_opts = self._free_blind_options() if kind != 0 else None
            output_path = self._ensure_output_path()
            if not output_path:
                return
            if Path(output_path).exists():
                answer = QMessageBox.question(self, "覆盖确认", f"输出文件已存在：\n{output_path}\n是否覆盖？",
                                              QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No)
                if answer != QMessageBox.StandardButton.Yes:
                    return
            custom = self.custom_radio.isChecked()
            carrier_path = self.carrier_picker.get() if custom else ""
            width, height = (0, 0) if custom else self._current_size()
            wm_path = self.free_wm_picker.get() if kind == 1 else ""
            bin_path = self.free_binary_picker.get() if kind == 2 else ""
            selected_payload_kind = kind
        except Exception as exc:  # noqa: BLE001
            self.error_label.setText(str(exc))
            self.error_label.setVisible(True)
            self.toast(str(exc), "error")
            return
        self._save_config()

        def worker():
            started = time.perf_counter()
            if selected_payload_kind != 0:
                carrier = load_image(carrier_path) if custom else blind.create_blank_carrier_image(width, height)
                if selected_payload_kind == 1:
                    with Image.open(wm_path) as wm:
                        wm.load()
                        wm_size = (wm.width, wm.height)
                        out = blind.embed_watermark_image(carrier, wm, free_opts)
                    bit_count = int(wm_size[0] * wm_size[1])
                    payload_bytes = bit_count
                    binary_size = 0
                    binary_name = ""
                else:
                    binary_data = Path(bin_path).read_bytes()
                    out = blind.embed_bytes(carrier, binary_data, free_opts)
                    wm_size = (0, 0)
                    binary_size = len(binary_data)
                    binary_name = Path(bin_path).name
                    bit_count = int(binary_size * 8)
                    payload_bytes = binary_size
                final_w, final_h = out.size
                saved = save_image_smart(out, output_path)
                return {
                    "path": saved,
                    "size": (final_w, final_h),
                    "algorithm": 1,
                    "payload_bytes": payload_bytes,
                    "strength": strength_value,
                    "luma_only": free_opts.luma_only,
                    "dual_layer": False,
                    "options": {
                        "adaptive_strength": free_opts.adaptive_strength,
                        "texture_visibility": free_opts.texture_visibility,
                        "saturation_headroom": free_opts.saturation_headroom,
                        "highlight_headroom": free_opts.highlight_headroom,
                        "downscale_robust": free_opts.downscale_robust,
                    },
                    "custom": custom,
                    "carrier": carrier_path,
                    "payload_kind": selected_payload_kind,
                    "bit_count": bit_count,
                    "wm_size": wm_size,
                    "binary_size": binary_size,
                    "binary_name": binary_name,
                    "elapsed": time.perf_counter() - started,
                }
            dual_layer = bool(self.dual_layer_cb.isChecked())
            if dual_layer:
                layers = [WatermarkLayer(payload, algorithm=0), WatermarkLayer(payload, algorithm=1)]
                if custom:
                    base = load_image(carrier_path)
                else:
                    base = watermark.create_carrier_image(
                        payload, width, height, WatermarkOptions(strength=24.0, algorithm=0))
                out = watermark.embed_layers(base, layers)
                final_w, final_h = out.size
            elif custom:
                img = load_image(carrier_path)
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
                "dual_layer": bool(self.dual_layer_cb.isChecked()),
                "options": {
                    "adaptive_strength": opts.adaptive_strength,
                    "texture_visibility": opts.texture_visibility,
                    "frame_ecc": opts.frame_ecc,
                    "saturation_headroom": opts.saturation_headroom,
                    "highlight_headroom": opts.highlight_headroom,
                    "downscale_robust": opts.downscale_robust,
                },
                "custom": custom,
                "carrier": carrier_path,
                "payload_kind": 0,
                "elapsed": time.perf_counter() - started,
            }

        set_active(self.run_btn, False)
        self.result_panel.set_status("busy", "正在生成水印…")
        started = self.run_task("生成水印", worker,
                                on_success=self._on_generate_success,
                                on_error=self._on_generate_error,
                                cancelable=False)
        if not started:
            self._refresh_validation()
            self.result_panel.set_status("idle", "就绪")

    def _on_generate_success(self, info: dict) -> None:
        self._last_info = info
        self._refresh_validation()
        try:
            self.preview.set_image(info["path"])
            self.result_preview.set_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        algo_name = "抗攻击盲水印" if info["algorithm"] == 1 else "标准 DCT"
        payload_kind = int(info.get("payload_kind", 0))
        if payload_kind != 0:
            mode_name = "水印图片" if payload_kind == 1 else "二进制文件"
            self.result_panel.set_status("success", f"自由水印生成成功（{mode_name}）")
            self.result_panel.set_note(f"耗时 {info.get('elapsed', 0):.2f} 秒")
            self.result_panel.set_result(info["path"])
            details = [
                ("输出尺寸", f"{info['size'][0]} × {info['size'][1]} 像素"),
                ("水印类型", f"自由水印·{mode_name}（blind_watermark 兼容）"),
                ("嵌入比特数", f"{info['bit_count']} 比特"),
            ]
            if payload_kind == 1:
                details.append(("水印图片", f"{info['wm_size'][0]} × {info['wm_size'][1]} 像素"))
            else:
                details.append(("二进制文件", f"{info['binary_name']}（{info['binary_size']} 字节）"))
            details.extend([
                ("强度 / 亮度", f"strength={info['strength']} · 仅亮度：{'是' if info['luma_only'] else '否'}"),
                ("高级开关", ", ".join(k for k, v in (info.get("options") or {}).items() if v) or "无"),
                ("载体来源", f"已有图片 {info['carrier']}" if info["custom"] else "默认空白载体"),
            ])
            self.result_panel.set_details(details)
            self.result_panel.set_hint("下一步：到“提取水印”页的“自由水印提取（图片/二进制）”区域直接提取，参数已自动填入。")
            # 把本次自由水印的提取参数同步到提取页，避免用户手工换算 bitCount / 水印宽高。
            try:
                extract_tab = self.app.tab_instances.get("extract")
                setter = getattr(extract_tab, "set_free_extract_hint", None)
                if callable(setter):
                    setter(payload_kind, wm_size=info.get("wm_size", (0, 0)),
                           bit_count=int(info.get("bit_count", 0)), source=info["path"],
                           mode_name=mode_name)
            except Exception:  # noqa: BLE001
                pass
            self.log(f"自由水印生成成功（{mode_name}，{info['bit_count']} 比特）：{info['path']}")
            self.toast("自由水印生成成功", "success")
        else:
            self.result_panel.set_status("success", "水印生成成功")
            self.result_panel.set_note(f"耗时 {info.get('elapsed', 0):.2f} 秒")
            self.result_panel.set_result(info["path"])
            self.result_panel.set_details([
                ("输出尺寸", f"{info['size'][0]} × {info['size'][1]} 像素"),
                ("水印载荷", f"{info['payload_bytes']} 字节（UTF-8）"),
                ("算法", f"{algo_name}（algorithm={info['algorithm']}）"),
                ("强度 / 亮度", f"strength={info['strength']} · 仅亮度：{'是' if info['luma_only'] else '否'}"),
                ("叠加双层", "是（DCT + 盲水印）" if info.get("dual_layer") else "否"),
                ("高级开关", ", ".join(k for k, v in (info.get("options") or {}).items() if v) or "无"),
                ("载体来源", f"已有图片 {info['carrier']}" if info["custom"] else "默认生成载体"),
            ])
            self.result_panel.set_hint("下一步：点击“打开输出文件”查看图片；可到“提取水印”页验证水印是否可恢复。")
            self.log(f"生成水印成功：{info['path']} ({algo_name}, {info['payload_bytes']} 字节, {info.get('elapsed', 0):.2f}s)")
        self.toast("水印生成成功", "success")
        try:
            self.app.set_current_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        self.app.emit("result", "generate", info)

    def _on_generate_error(self, exc: Exception, tb: str) -> None:
        self._refresh_validation()
        message = getattr(exc, "message", str(exc))
        self.error_label.setText(f"生成失败：{message}")
        self.error_label.setVisible(True)
        self.result_panel.set_status("error", "水印生成失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(message)
        self.result_panel.set_details([("错误类型", type(exc).__name__)])
        self.result_panel.set_hint("排查建议：检查输出目录是否有写入权限、载体图片是否可读；若提示容量不足，请增大载体尺寸或缩短水印文本。")
        self.log(f"生成失败：{message}\n{tb}")
        self.toast(f"生成失败：{message}", "error")

    # ------------------------------------------------------------------ 代码导出与打开
    def _python_snippet(self) -> str:
        payload = self._payload()
        kind = self._payload_kind()
        try:
            if kind != 0:
                out_path = self.output_picker.get() or "watermarked.png"
                custom = self.custom_radio.isChecked()
                carrier_expr = (f"Image.open({q(self.carrier_picker.get())}).convert('RGBA')"
                                if custom else "blind.create_blank_carrier_image(600, 600)")
                if kind == 1:
                    wm_path = self.free_wm_picker.get() or "watermark.png"
                    return (
                        "from PIL import Image\n"
                        "from qcore_watermark import blind, BlindWatermarkOptions\n\n"
                        f"carrier = {carrier_expr}\n"
                        f"wm = Image.open({q(wm_path)})\n"
                        "out = blind.embed_watermark_image(carrier, wm, BlindWatermarkOptions())\n"
                        f"out.save({q(out_path)})\n"
                    )
                bin_path = self.free_binary_picker.get() or "payload.bin"
                return (
                    "from PIL import Image\n"
                    "from qcore_watermark import blind, BlindWatermarkOptions\n\n"
                    f"carrier = {carrier_expr}\n"
                    f"payload = open({q(bin_path)}, 'rb').read()\n"
                    "out = blind.embed_bytes(carrier, payload, BlindWatermarkOptions())\n"
                    f"out.save({q(out_path)})\n"
                )
            opts = self._build_options(payload)
            out_path = self.output_picker.get() or "watermarked.png"
            if self.custom_radio.isChecked():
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

    def _copy_python(self) -> None:
        copy_to_clipboard(self, self._python_snippet())
        self.toast("已复制 Python 代码", "success")
        self.log("已复制 Python 代码到剪贴板")

    def _cli_snippet(self) -> str:
        payload = self._payload()
        if self._payload_kind() != 0:
            return "# 自由水印（水印图片 / 二进制文件）请使用 Python API 或桌面界面；CLI generate 仅支持文本载荷"
        try:
            opts = self._build_options(payload)
            out_path = self.output_picker.get() or "watermarked.png"
            if self.custom_radio.isChecked():
                return "# CLI generate 使用默认载体；自定义载体请使用 Python API 或桌面界面"
            w, h = self._current_size()
            algo = "blind" if opts.algorithm == 1 else "dct"
            parts = ["qcore-watermark", "generate", repr(payload), "-o", repr(out_path),
                     "--size", f"{w}x{h}", "--algorithm", algo, "--strength", str(int(opts.strength))]
            if opts.luma_only:
                parts.append("--luma-only")
            return " ".join(parts)
        except Exception as exc:  # noqa: BLE001
            return f"# 参数尚不完整：{exc}"

    def _copy_cli(self) -> None:
        copy_to_clipboard(self, self._cli_snippet())
        self.toast("已复制 CLI 命令", "success")
        self.log("已复制 CLI 命令到剪贴板")

    def _open_output_dir(self) -> None:
        path = self.output_picker.get()
        if path:
            open_path_external(Path(path).expanduser().parent)
        else:
            self.toast("尚未设置输出路径", "warning")

    def _open_output_file(self) -> None:
        path = self._last_info.get("path") or self.output_picker.get()
        if path and Path(path).exists():
            open_path_external(Path(path))
        else:
            self.toast("输出文件尚不存在", "warning")

    def focus_primary_path(self) -> bool:
        if self.custom_radio.isChecked():
            self.carrier_picker.focus_entry()
        else:
            self.output_picker.focus_entry()
        return True
