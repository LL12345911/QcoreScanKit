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

from .. import watermark
from .._image import load_image
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_label, make_scroll_body, make_text_edit,
    open_path_external, parse_float, parse_int, parse_size, q, save_image_smart,
)
from ..watermark import WatermarkOptions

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
                                         placeholder="选择已有图片，或直接拖拽图片到窗口")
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
        payload_head = QHBoxLayout()
        payload_head.addWidget(make_label("水印文本 / 元数据 JSON", "section"))
        payload_head.addStretch(1)
        self.load_file_btn = make_button("从文本文件载入", "ghost", self._load_payload_file)
        self.sample_btn = make_button("插入示例 JSON", "ghost", self._insert_json)
        self.clear_payload_btn = make_button("清空", "ghost", self._clear_payload)
        self.reset_payload_btn = make_button("重置默认", "ghost", self._reset_payload)
        for btn in (self.load_file_btn, self.sample_btn, self.clear_payload_btn, self.reset_payload_btn):
            payload_head.addWidget(btn)
        payload_body.addLayout(payload_head)
        self.payload_text = make_text_edit("输入水印文本或 JSON 元数据…")
        self.payload_text.setMinimumHeight(96)
        self.payload_text.setMaximumHeight(170)
        self.payload_text.textChanged.connect(self._schedule_capacity)
        payload_body.addWidget(self.payload_text)

        self.capacity_label = QLabel("")
        self.capacity_label.setWordWrap(True)
        setattr(self.capacity_label, "_role", "muted")
        self.capacity_label.setObjectName("muted")
        payload_body.addWidget(self.capacity_label)
        self.algo_desc_label = QLabel("")
        self.algo_desc_label.setObjectName("hint")
        self.algo_desc_label.setWordWrap(True)
        payload_body.addWidget(self.algo_desc_label)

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
        payload_body.addLayout(opt_row)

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
        })
        self.config.set("generate", section)

    def on_close(self) -> None:
        self._save_config()

    def _output_dir(self) -> Path:
        configured = str(self.config.get("default_output_dir", "") or "").strip()
        if configured:
            return Path(configured).expanduser()
        recent = self.config.recent_dir("save") if hasattr(self.config, "recent_dir") else ""
        if recent:
            return Path(recent)
        return Path.home() / "QcoreWatermarkOutput"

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
        self.carrier_picker.setEnabled(custom)
        self.size_box.setEnabled(not custom)
        if custom:
            path = self.carrier_picker.get()
            if path and Path(path).exists():
                self._on_carrier_changed(path)
            else:
                self.preview.clear("请选择载体图片")
        else:
            self.preview.clear(f"默认空白载体\n{self.width_spin.value()} × {self.height_spin.value()} 像素")
        self._update_capacity()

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
                self.preview.clear("图片不存在或路径无效")
            else:
                self.preview.clear("请选择载体图片")
        self._update_capacity()

    def on_drop_paths(self, paths: list[str]) -> bool:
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
        return WatermarkOptions(strength=strength, algorithm=self._resolved_algorithm(payload),
                                luma_only=bool(self.luma_only.isChecked()))

    def _update_capacity(self) -> None:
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
        payload = self._payload()
        if not payload:
            errors.append("请输入水印文本或元数据")
        else:
            size = len(payload.encode("utf-8"))
            mode = self.algorithm.currentIndex()
            resolved = self._resolved_algorithm(payload)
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
        if self.custom_radio.isChecked():
            carrier = self.carrier_picker.get()
            if not carrier:
                errors.append("请选择载体图片")
            elif not Path(carrier).exists():
                errors.append("载体图片不存在")
        else:
            if self.width_spin.value() <= 0 or self.height_spin.value() <= 0:
                errors.append("载体尺寸必须大于 0")
        message = errors[0] if errors else ""
        self.error_label.setText(message)
        self.error_label.setVisible(bool(message))
        self.run_btn.setEnabled(not errors and not self.app.busy)
        if self.app.busy:
            self.run_btn.setEnabled(False)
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
        try:
            opts = self._build_options(payload)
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
        except Exception as exc:  # noqa: BLE001
            self.error_label.setText(str(exc))
            self.error_label.setVisible(True)
            self.toast(str(exc), "error")
            return
        self._save_config()

        def worker():
            started = time.perf_counter()
            if custom:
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
                "custom": custom,
                "carrier": carrier_path,
                "elapsed": time.perf_counter() - started,
            }

        self.run_btn.setEnabled(False)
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
        try:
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
