"""盲水印与自由水印页签：固定帧盲水印、自由字符串/比特流/水印图片嵌入与提取。"""

from __future__ import annotations

from pathlib import Path
from typing import Any, Optional

import numpy as np
from PIL import Image
from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (
    QButtonGroup, QCheckBox, QFileDialog, QGridLayout, QGroupBox, QHBoxLayout, QLabel,
    QLineEdit, QRadioButton, QSpinBox, QStackedWidget, QTabWidget, QVBoxLayout, QWidget,
)

from .. import blind
from .._image import load_image
from ..errors import BlindWatermarkOptions
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_label, make_scroll_body, make_text_edit,
    open_path_external, save_image_smart,
)


class BlindTab(BaseTab):
    title = "盲水印 / 自由水印"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._last_free_image: Optional[Image.Image] = None
        self._build_ui()
        self._sync_fixed_source()
        self._sync_free_source()
        self._switch_free_mode()
        self._update_capacity()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        top = QHBoxLayout()
        top.setSpacing(12)

        left = QVBoxLayout()
        left.setSpacing(10)
        self.show_adv = QCheckBox("显示盲水印高级参数（d1 / d2 / 密码 / 快速模式 / 仅亮度 / 自适应强度）")
        self.show_adv.toggled.connect(self._toggle_adv)
        left.addWidget(self.show_adv)

        self.adv_box = QGroupBox("盲水印高级参数（所有操作共享）")
        adv_layout = QGridLayout(self.adv_box)
        adv_layout.setContentsMargins(12, 14, 12, 10)
        adv_layout.setHorizontalSpacing(12)
        adv_layout.setVerticalSpacing(8)
        self.d1_spin = QSpinBox()
        self.d1_spin.setRange(8, 128)
        self.d1_spin.setValue(36)
        self.d2_spin = QSpinBox()
        self.d2_spin.setRange(0, 64)
        self.d2_spin.setValue(20)
        self.pwd_image_edit = QLineEdit("1")
        self.pwd_image_edit.setMaximumWidth(100)
        self.pwd_wm_edit = QLineEdit("1")
        self.pwd_wm_edit.setMaximumWidth(100)
        adv_layout.addWidget(make_label("d1（8..128）", "muted"), 0, 0)
        adv_layout.addWidget(self.d1_spin, 0, 1)
        adv_layout.addWidget(make_label("d2（0..64）", "muted"), 0, 2)
        adv_layout.addWidget(self.d2_spin, 0, 3)
        adv_layout.addWidget(make_label("passwordImage", "muted"), 1, 0)
        adv_layout.addWidget(self.pwd_image_edit, 1, 1)
        adv_layout.addWidget(make_label("passwordWatermark", "muted"), 1, 2)
        adv_layout.addWidget(self.pwd_wm_edit, 1, 3)
        flags = QHBoxLayout()
        flags.setSpacing(18)
        self.fast_mode_cb = QCheckBox("fastMode")
        self.luma_only_cb = QCheckBox("lumaOnly")
        self.adaptive_cb = QCheckBox("adaptiveStrength")
        for cb in (self.fast_mode_cb, self.luma_only_cb, self.adaptive_cb):
            flags.addWidget(cb)
        flags.addStretch(1)
        adv_layout.addLayout(flags, 2, 0, 1, 4)
        self.adv_box.setVisible(False)
        left.addWidget(self.adv_box)

        self.notebook = QTabWidget()
        self.fixed_tab = QWidget()
        self.free_tab = QWidget()
        self.notebook.addTab(self.fixed_tab, "固定帧盲水印")
        self.notebook.addTab(self.free_tab, "自由水印")
        self._build_fixed(self.fixed_tab)
        self._build_free(self.free_tab)
        left.addWidget(self.notebook, 1)

        right = Card("结果预览与任务信息")
        self.preview = ImagePreview(right, min_height=230)
        self.preview.setMinimumWidth(300)
        right.body.addWidget(self.preview)
        self.info_panel = ResultPanel(right, height=190, copy_text="复制任务信息",
                                      placeholder="任务信息将显示在这里")
        self.info_text = self.info_panel.text_edit
        right.body.addWidget(self.info_panel)

        top.addLayout(left, 3)
        top.addWidget(right, 2)
        body.addLayout(top)

    def _fixed_layout(self, parent: QWidget) -> QVBoxLayout:
        layout = QVBoxLayout(parent)
        layout.setContentsMargins(12, 12, 12, 12)
        layout.setSpacing(8)
        return layout

    def _source_row(self, layout: QVBoxLayout, name: str) -> tuple[QRadioButton, QRadioButton]:
        row = QHBoxLayout()
        blank = QRadioButton("默认空白载体（无可见图案底图）")
        custom = QRadioButton("已有图片")
        group = QButtonGroup(self)
        group.addButton(blank, 0)
        group.addButton(custom, 1)
        blank.setChecked(True)
        row.addWidget(blank)
        row.addWidget(custom)
        row.addStretch(1)
        layout.addLayout(row)
        setattr(self, f"{name}_blank_radio", blank)
        setattr(self, f"{name}_custom_radio", custom)
        setattr(self, f"{name}_source_group", group)
        return blank, custom

    def _size_row(self, layout: QVBoxLayout, prefix: str) -> tuple[QSpinBox, QSpinBox]:
        row = QHBoxLayout()
        row.addWidget(make_label("空白载体尺寸：宽", "muted"))
        w = QSpinBox()
        w.setRange(16, 20000)
        w.setValue(600)
        w.setSuffix(" px")
        row.addWidget(w)
        row.addWidget(make_label("高", "muted"))
        h = QSpinBox()
        h.setRange(16, 20000)
        h.setValue(600)
        h.setSuffix(" px")
        row.addWidget(h)
        row.addStretch(1)
        layout.addLayout(row)
        w.valueChanged.connect(self._schedule_capacity)
        h.valueChanged.connect(self._schedule_capacity)
        setattr(self, f"{prefix}_w_spin", w)
        setattr(self, f"{prefix}_h_spin", h)
        return w, h

    def _build_fixed(self, parent: QWidget) -> None:
        layout = self._fixed_layout(parent)
        self.fixed_blank_radio, self.fixed_custom_radio = self._source_row(layout, "fixed")
        self.fixed_blank_radio.toggled.connect(self._sync_fixed_source)
        self.fixed_w_spin, self.fixed_h_spin = self._size_row(layout, "fixed")
        self.fixed_carrier = PathPicker(self, "已有图片", mode="open",
                                        on_change=lambda *_: self._schedule_capacity())
        layout.addWidget(self.fixed_carrier)
        layout.addWidget(make_label("固定帧载荷（UTF-8，最多 58 字节）", "muted"))
        self.fixed_payload = make_text_edit("输入固定帧载荷…")
        self.fixed_payload.setMinimumHeight(64)
        self.fixed_payload.setMaximumHeight(90)
        self.fixed_payload.setPlainText("QcoreScanKit-固定帧盲水印")
        self.fixed_payload.textChanged.connect(self._schedule_capacity)
        layout.addWidget(self.fixed_payload)
        self.fixed_capacity_label = make_label("", "muted")
        self.fixed_capacity_label.setWordWrap(True)
        layout.addWidget(self.fixed_capacity_label)
        self.fixed_output = PathPicker(self, "保存为", mode="save",
                                       placeholder="例如 blind_fixed.png")
        layout.addWidget(self.fixed_output)
        gen_row = QHBoxLayout()
        self.fixed_gen_btn = make_button("生成固定帧盲水印", "primary", self._run_fixed_generate)
        self.fixed_open_dir_btn = make_button("打开输出目录", "secondary",
                                               lambda: self._open_dir(self.fixed_output.get()))
        self.fixed_copy_gen_btn = make_button("复制结果", "ghost", lambda: self._copy_text(self._fixed_gen_text))
        gen_row.addWidget(self.fixed_gen_btn)
        gen_row.addWidget(self.fixed_open_dir_btn)
        gen_row.addWidget(self.fixed_copy_gen_btn)
        gen_row.addStretch(1)
        layout.addLayout(gen_row)
        self._fixed_gen_text = ""

        line = QLabel("提取固定帧盲水印")
        line.setObjectName("section")
        layout.addWidget(line)
        self.fixed_extract_picker = PathPicker(self, "图片路径", mode="open",
                                               on_change=self._on_fixed_extract_path)
        layout.addWidget(self.fixed_extract_picker)
        ext_row = QHBoxLayout()
        self.fixed_extract_btn = make_button("提取固定帧盲水印", "secondary", self._run_fixed_extract)
        self.fixed_copy_extract_btn = make_button("复制结果", "ghost", lambda: self._copy_current_info())
        ext_row.addWidget(self.fixed_extract_btn)
        ext_row.addWidget(self.fixed_copy_extract_btn)
        ext_row.addStretch(1)
        layout.addLayout(ext_row)

    def _build_free(self, parent: QWidget) -> None:
        layout = self._fixed_layout(parent)
        self.free_blank_radio, self.free_custom_radio = self._source_row(layout, "free")
        self.free_blank_radio.toggled.connect(self._sync_free_source)
        self.free_w_spin, self.free_h_spin = self._size_row(layout, "free")
        self.free_carrier = PathPicker(self, "已有图片", mode="open",
                                       on_change=lambda *_: self._schedule_capacity())
        layout.addWidget(self.free_carrier)
        self.free_capacity_label = make_label("", "muted")
        self.free_capacity_label.setWordWrap(True)
        layout.addWidget(self.free_capacity_label)

        mode_row = QHBoxLayout()
        mode_row.addWidget(make_label("水印内容类型", "muted"))
        self.free_raw_radio = QRadioButton("原始字符串")
        self.free_bits_radio = QRadioButton("比特流")
        self.free_image_radio = QRadioButton("水印图片")
        self.free_mode_group = QButtonGroup(self)
        self.free_mode_group.addButton(self.free_raw_radio, 0)
        self.free_mode_group.addButton(self.free_bits_radio, 1)
        self.free_mode_group.addButton(self.free_image_radio, 2)
        self.free_raw_radio.setChecked(True)
        for rb in (self.free_raw_radio, self.free_bits_radio, self.free_image_radio):
            rb.toggled.connect(self._switch_free_mode)
            mode_row.addWidget(rb)
        mode_row.addStretch(1)
        layout.addLayout(mode_row)

        self.free_mode_stack = QStackedWidget()
        self.free_mode_stack.setMinimumHeight(112)
        # 原始字符串
        raw_page = QWidget()
        raw_layout = QVBoxLayout(raw_page)
        raw_layout.setContentsMargins(0, 4, 0, 0)
        raw_layout.setSpacing(4)
        raw_layout.addWidget(make_label("自由水印文本", "muted"))
        self.free_raw_text = make_text_edit("自由水印文本…")
        self.free_raw_text.setMaximumHeight(74)
        self.free_raw_text.setPlainText("QcoreScanKit-FreeWatermark")
        self.free_raw_text.textChanged.connect(self._schedule_capacity)
        raw_layout.addWidget(self.free_raw_text)
        self.free_raw_bits_label = make_label("", "hint")
        raw_layout.addWidget(self.free_raw_bits_label)
        self.free_mode_stack.addWidget(raw_page)
        # 比特流
        bits_page = QWidget()
        bits_layout = QVBoxLayout(bits_page)
        bits_layout.setContentsMargins(0, 4, 0, 0)
        bits_layout.setSpacing(4)
        bits_layout.addWidget(make_label("比特流（仅 0/1，可含空格换行）", "muted"))
        self.free_bits_text = make_text_edit("例如 101100111000...")
        self.free_bits_text.setMaximumHeight(74)
        self.free_bits_text.setPlainText("101100111000111100001010")
        self.free_bits_text.textChanged.connect(self._schedule_capacity)
        bits_layout.addWidget(self.free_bits_text)
        self.free_bits_count_label = make_label("", "hint")
        bits_layout.addWidget(self.free_bits_count_label)
        self.free_mode_stack.addWidget(bits_page)
        # 水印图片
        img_page = QWidget()
        img_layout = QVBoxLayout(img_page)
        img_layout.setContentsMargins(0, 4, 0, 0)
        img_layout.setSpacing(4)
        self.free_wm_picker = PathPicker(self, "水印图片", mode="open",
                                         on_change=lambda *_: self._update_free_info_vars())
        img_layout.addWidget(self.free_wm_picker)
        self.free_image_info_label = make_label("水印图片会按灰度>128 转为 0/1 比特并嵌入其全部像素位", "hint")
        self.free_image_info_label.setWordWrap(True)
        img_layout.addWidget(self.free_image_info_label)
        self.free_mode_stack.addWidget(img_page)
        layout.addWidget(self.free_mode_stack)

        self.free_output = PathPicker(self, "保存为", mode="save",
                                      placeholder="例如 blind_free.png")
        layout.addWidget(self.free_output)
        gen_row = QHBoxLayout()
        self.free_gen_btn = make_button("生成自由水印", "primary", self._run_free_generate)
        self.free_open_dir_btn = make_button("打开输出目录", "secondary",
                                              lambda: self._open_dir(self.free_output.get()))
        self.free_copy_gen_btn = make_button("复制结果", "ghost", lambda: self._copy_text(self._free_gen_text))
        gen_row.addWidget(self.free_gen_btn)
        gen_row.addWidget(self.free_open_dir_btn)
        gen_row.addWidget(self.free_copy_gen_btn)
        gen_row.addStretch(1)
        layout.addLayout(gen_row)
        self._free_gen_text = ""

        line = QLabel("提取自由水印")
        line.setObjectName("section")
        layout.addWidget(line)
        self.free_extract_picker = PathPicker(self, "图片路径", mode="open",
                                              on_change=self._on_free_extract_path)
        layout.addWidget(self.free_extract_picker)
        params = QGridLayout()
        params.setHorizontalSpacing(10)
        params.setVerticalSpacing(6)
        self.free_extract_raw_bits_edit = QLineEdit("")
        self.free_extract_raw_bits_edit.setFixedWidth(100)
        self.free_extract_bits_count_edit = QLineEdit("")
        self.free_extract_bits_count_edit.setFixedWidth(100)
        self.free_extract_w_edit = QLineEdit("")
        self.free_extract_w_edit.setFixedWidth(100)
        self.free_extract_h_edit = QLineEdit("")
        self.free_extract_h_edit.setFixedWidth(100)
        params.addWidget(make_label("文本 bitCount", "muted"), 0, 0)
        params.addWidget(self.free_extract_raw_bits_edit, 0, 1)
        params.addWidget(make_label("比特流 bitCount", "muted"), 0, 2)
        params.addWidget(self.free_extract_bits_count_edit, 0, 3)
        params.addWidget(make_label("水印宽", "muted"), 1, 0)
        params.addWidget(self.free_extract_w_edit, 1, 1)
        params.addWidget(make_label("水印高", "muted"), 1, 2)
        params.addWidget(self.free_extract_h_edit, 1, 3)
        params.setColumnStretch(4, 1)
        layout.addLayout(params)
        ext_row = QHBoxLayout()
        self.free_extract_btn = make_button("提取自由水印", "secondary", self._run_free_extract)
        self.free_copy_extract_btn = make_button("复制结果", "ghost", lambda: self._copy_current_info())
        self.free_save_img_btn = make_button("保存提取的水印图片…", "secondary", self._save_free_extracted_image)
        ext_row.addWidget(self.free_extract_btn)
        ext_row.addWidget(self.free_copy_extract_btn)
        ext_row.addWidget(self.free_save_img_btn)
        ext_row.addStretch(1)
        layout.addLayout(ext_row)

    # ------------------------------------------------------------------ 高级参数
    def _toggle_adv(self, *_args) -> None:
        self.adv_box.setVisible(bool(self.show_adv.isChecked()))

    def _blind_options(self) -> BlindWatermarkOptions:
        d1 = float(self.d1_spin.value())
        d2 = float(self.d2_spin.value())
        if not (8.0 <= d1 <= 128.0):
            raise ValueError("d1 需在 8..127 之间")
        if not (0.0 <= d2 <= 64.0):
            raise ValueError("d2 需在 0..64 之间")
        def _int(text: str, name: str) -> int:
            try:
                return int(str(text).strip())
            except Exception as exc:  # noqa: BLE001
                raise ValueError(f"{name} 需为整数") from exc
        return BlindWatermarkOptions(
            d1=d1, d2=d2,
            password_image=_int(self.pwd_image_edit.text(), "passwordImage"),
            password_watermark=_int(self.pwd_wm_edit.text(), "passwordWatermark"),
            fast_mode=bool(self.fast_mode_cb.isChecked()),
            luma_only=bool(self.luma_only_cb.isChecked()),
            adaptive_strength=bool(self.adaptive_cb.isChecked()),
        )

    # ------------------------------------------------------------------ 拖拽与来源
    def on_drop_paths(self, paths: list[str]) -> bool:
        image = first_image_path(paths)
        if not image:
            self.toast("盲水印页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        if self.notebook.currentIndex() == 0:
            self.fixed_custom_radio.setChecked(True)
            self._sync_fixed_source()
            self.fixed_carrier.set(image)
        else:
            self.free_custom_radio.setChecked(True)
            self._sync_free_source()
            self.free_carrier.set(image)
        try:
            self.preview.set_image(image)
        except Exception:  # noqa: BLE001
            pass
        self.toast(f"已载入拖入图片：{Path(image).name}", "success")
        self.log(f"拖入盲水印图片：{image}")
        return True

    def _sync_fixed_source(self, *_args) -> None:
        custom = self.fixed_custom_radio.isChecked()
        self.fixed_carrier.setEnabled(custom)
        self.fixed_w_spin.setEnabled(not custom)
        self.fixed_h_spin.setEnabled(not custom)
        self._update_capacity()

    def _sync_free_source(self, *_args) -> None:
        custom = self.free_custom_radio.isChecked()
        self.free_carrier.setEnabled(custom)
        self.free_w_spin.setEnabled(not custom)
        self.free_h_spin.setEnabled(not custom)
        self._update_capacity()

    def _switch_free_mode(self, *_args) -> None:
        idx = 0
        if self.free_bits_radio.isChecked():
            idx = 1
        elif self.free_image_radio.isChecked():
            idx = 2
        self.free_mode_stack.setCurrentIndex(idx)
        self._update_free_info_vars()

    # ------------------------------------------------------------------ 容量与提示
    def _schedule_capacity(self, *_args) -> None:
        QTimer.singleShot(0, self._update_capacity)

    def _parsed_free_bits(self) -> np.ndarray:
        text = self.free_bits_text.toPlainText()
        if any(ch not in "01 \t\r\n" for ch in text):
            raise ValueError("比特流只能包含 0、1 和空白字符")
        cleaned = "".join(ch for ch in text if ch in "01")
        if not cleaned:
            raise ValueError("比特流不能为空，且只能包含 0 和 1")
        return np.frombuffer(bytes(int(ch) for ch in cleaned), dtype=np.uint8)

    def _free_carrier_size(self) -> tuple[int, int]:
        if self.free_custom_radio.isChecked():
            path = self.free_carrier.get()
            if not path:
                raise ValueError("请选择已有图片")
            with Image.open(path) as img:
                return img.width, img.height
        return int(self.free_w_spin.value()), int(self.free_h_spin.value())

    @staticmethod
    def _free_capacity_bits(w: int, h: int) -> int:
        return max(blind._block_count_for_size(w, h) - 1, 0)  # noqa: SLF001

    def _update_free_info_vars(self) -> None:
        raw = self.free_raw_text.toPlainText() if hasattr(self, "free_raw_text") else ""
        try:
            count = blind.raw_string_bit_count(raw) if raw else 0
            self.free_raw_bits_label.setText(f"UTF-8 比特数：{count}（提取时填入该 bitCount）" if raw else "")
        except Exception as exc:  # noqa: BLE001
            self.free_raw_bits_label.setText(f"文本信息不可用：{exc}")
        try:
            bits = self._parsed_free_bits()
            self.free_bits_count_label.setText(f"比特数：{len(bits)}")
        except Exception as exc:  # noqa: BLE001
            self.free_bits_count_label.setText(f"比特流无效：{exc}")
        wm_path = self.free_wm_picker.get()
        if wm_path and Path(wm_path).exists():
            try:
                with Image.open(wm_path) as img:
                    self.free_image_info_label.setText(
                        f"水印图片 {img.width} × {img.height}，共 {img.width * img.height} 比特（按灰度 >128 二值化）")
            except Exception as exc:  # noqa: BLE001
                self.free_image_info_label.setText(f"水印图片无法读取：{exc}")
        else:
            self.free_image_info_label.setText("水印图片会按灰度>128 转为 0/1 比特并嵌入其全部像素位")

    def _update_capacity(self) -> None:
        try:
            self._update_free_info_vars()
        except Exception:  # noqa: BLE001
            pass
        # 固定帧容量
        try:
            if self.fixed_custom_radio.isChecked():
                path = self.fixed_carrier.get()
                if path and Path(path).exists():
                    with Image.open(path) as img:
                        fw, fh = img.width, img.height
                else:
                    fw = fh = 0
            else:
                fw, fh = int(self.fixed_w_spin.value()), int(self.fixed_h_spin.value())
            if fw > 0 and fh > 0:
                blocks = blind._block_count_for_size(fw, fh)  # noqa: SLF001
                payload = self.fixed_payload.toPlainText()
                nbytes = len(payload.encode("utf-8"))
                need_bits = (blind.BLIND_LEGACY_FRAME_BITS if nbytes <= blind.BLIND_LEGACY_PAYLOAD_BYTES
                             else blind.BLIND_FRAME_BITS)
                ok = blocks >= need_bits
                self.fixed_capacity_label.setText(
                    f"载荷 {nbytes} 字节（上限 {blind.BLIND_PAYLOAD_BYTES}）   载体 {fw}×{fh}："
                    f"分块数 {blocks}，需要 {need_bits} 块（{'满足' if ok else '不足，请放大尺寸'}）"
                )
            else:
                self.fixed_capacity_label.setText("请填写尺寸或选择有效载体图片")
        except Exception as exc:  # noqa: BLE001
            self.fixed_capacity_label.setText(f"固定帧容量信息不可用：{exc}")
        # 自由水印容量
        try:
            if self.free_custom_radio.isChecked():
                path = self.free_carrier.get()
                if path and Path(path).exists():
                    with Image.open(path) as img:
                        w, h = img.width, img.height
                else:
                    w = h = 0
            else:
                w, h = int(self.free_w_spin.value()), int(self.free_h_spin.value())
            if w > 0 and h > 0:
                max_bits = self._free_capacity_bits(w, h)
                self.free_capacity_label.setText(
                    f"载体 {w}×{h}：自由水印最大可嵌入 {max_bits} 比特（约 {max_bits // 8} 字节）"
                )
            else:
                self.free_capacity_label.setText("请填写尺寸或选择有效载体图片")
        except Exception as exc:  # noqa: BLE001
            self.free_capacity_label.setText(f"自由水印容量信息不可用：{exc}")

    # ------------------------------------------------------------------ 通用输出
    def _ensure_output(self, picker: PathPicker, initial: str) -> str:
        path = picker.get()
        if path:
            if not Path(path).suffix:
                path += ".png"
                picker.set(path, notify=False)
            return path
        base = str(self.config.get("default_output_dir", "") or "").strip()
        folder = Path(base).expanduser() if base else Path.home() / "QcoreWatermarkOutput"
        path = str(folder / initial)
        picker.set(path, notify=False)
        return path

    def _write_info(self, text: str, status: str = "idle", note: str = "",
                    details: Optional[list[tuple[str, str]]] = None) -> None:
        self.info_panel.set_status(status, {"success": "完成", "error": "失败", "busy": "处理中"}.get(status, "就绪"))
        self.info_panel.set_note(note)
        self.info_panel.set_result(text)
        self.info_panel.set_details(details or [])
        self.info_panel.set_hint("")

    def _on_fixed_extract_path(self, path: str) -> None:
        if path and Path(path).exists():
            try:
                self.preview.set_image(path)
            except Exception:  # noqa: BLE001
                pass

    def _on_free_extract_path(self, path: str) -> None:
        if path and Path(path).exists():
            try:
                self.preview.set_image(path)
            except Exception:  # noqa: BLE001
                pass

    # ------------------------------------------------------------------ 固定帧操作
    def _run_fixed_generate(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        payload = self.fixed_payload.toPlainText()
        if not payload:
            self._write_info("请输入固定帧载荷", "error")
            self.toast("请输入固定帧载荷", "error")
            return
        data = payload.encode("utf-8")
        if len(data) > blind.BLIND_PAYLOAD_BYTES:
            self._write_info(f"固定帧最多 {blind.BLIND_PAYLOAD_BYTES} 字节，当前 {len(data)} 字节", "error")
            self.toast("固定帧载荷过长", "error")
            return
        try:
            opts = self._blind_options()
            out_path = self._ensure_output(self.fixed_output, "blind_fixed.png")
            custom = self.fixed_custom_radio.isChecked()
            carrier_path = self.fixed_carrier.get() if custom else ""
            if custom and not carrier_path:
                raise ValueError("请选择已有图片")
            w = int(self.fixed_w_spin.value())
            h = int(self.fixed_h_spin.value())
        except Exception as exc:  # noqa: BLE001
            self._write_info(f"参数错误：{exc}", "error")
            self.toast(f"参数错误：{exc}", "error")
            return

        def worker():
            if custom:
                carrier = load_image(carrier_path)
                out = blind.embed_image(carrier, payload, opts)
            else:
                out = blind.create_carrier_image(payload, w, h, opts)
            saved = save_image_smart(out, out_path)
            return {"path": saved, "size": out.size, "payload_bytes": len(data)}

        self._fixed_gen_text = "正在生成固定帧盲水印…"
        self.fixed_gen_btn.setEnabled(False)
        started = self.run_task("生成固定帧盲水印", worker, on_success=self._on_fixed_generated,
                                on_error=self._on_fixed_generate_error, cancelable=False)
        if not started:
            self.fixed_gen_btn.setEnabled(True)

    def _on_fixed_generated(self, info: dict) -> None:
        self.fixed_gen_btn.setEnabled(True)
        try:
            self.preview.set_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        self.fixed_extract_picker.set(info["path"], notify=False)
        self._fixed_gen_text = info["path"]
        self._write_info(
            f"固定帧盲水印生成成功\n输出：{info['path']}\n尺寸：{info['size'][0]} × {info['size'][1]}\n"
            f"载荷：{info['payload_bytes']} 字节",
            "success",
            details=[("输出路径", info["path"]), ("尺寸", f"{info['size'][0]} × {info['size'][1]}"),
                     ("载荷字节", str(info["payload_bytes"]))],
        )
        self.log(f"固定帧盲水印已生成：{info['path']}")
        try:
            self.app.set_current_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        self.app.emit("result", "blind_fixed_generate", info)

    def _on_fixed_generate_error(self, exc: Exception, tb: str) -> None:
        self.fixed_gen_btn.setEnabled(True)
        msg = getattr(exc, "message", str(exc))
        self._fixed_gen_text = f"生成失败：{msg}"
        self._write_info(f"生成失败：{msg}", "error")
        self.log(f"固定帧盲水印生成失败：{msg}\n{tb}")
        self.toast(f"生成失败：{msg}", "error")

    def _run_fixed_extract(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        path = self.fixed_extract_picker.get()
        if not path or not Path(path).exists():
            self._write_info("请选择要提取的图片路径", "error")
            self.toast("请选择要提取的图片路径", "warning")
            return
        try:
            opts = self._blind_options()
        except Exception as exc:  # noqa: BLE001
            self._write_info(f"参数错误：{exc}", "error")
            self.toast(f"参数错误：{exc}", "error")
            return

        def worker():
            img = Image.open(path)
            img.load()
            res = blind.extract(img, opts)
            if res is None:
                raise RuntimeError("未检测到固定帧盲水印")
            return res

        self.fixed_extract_btn.setEnabled(False)
        self.run_task("提取固定帧盲水印", worker, on_success=self._on_fixed_extracted,
                      on_error=self._on_fixed_extract_failed, cancelable=False)

    def _on_fixed_extracted(self, res: Any) -> None:
        self.fixed_extract_btn.setEnabled(True)
        text = res.text or ""
        try:
            self.preview.set_image(self.fixed_extract_picker.get())
        except Exception:  # noqa: BLE001
            pass
        self._write_info(
            text,
            "success",
            details=[
                ("valid", str(res.valid)), ("confidence", f"{res.confidence:.4f}"),
                ("block_count", str(res.block_count)), ("frame_bits", str(res.frame_bits)),
                ("payload 字节数", str(len(res.payload_data))), ("payload hex", res.payload_data.hex()),
            ],
        )
        self._fixed_gen_text = text
        self.log(f"固定帧盲水印提取成功：{text}")
        self.toast("固定帧盲水印提取成功", "success")
        self.app.emit("result", "blind_fixed_extract", res.json_dict())

    def _on_fixed_extract_failed(self, exc: Exception, tb: str) -> None:
        self.fixed_extract_btn.setEnabled(True)
        msg = getattr(exc, "message", str(exc))
        self._fixed_gen_text = f"提取失败：{msg}"
        self._write_info(f"提取失败：{msg}", "error")
        self.log(f"固定帧盲水印提取失败：{msg}\n{tb}")
        self.toast(f"提取失败：{msg}", "error")

    # ------------------------------------------------------------------ 自由水印操作
    def _run_free_generate(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        mode = self.free_mode_stack.currentIndex()
        try:
            opts = self._blind_options()
            out_path = self._ensure_output(self.free_output, "blind_free.png")
            raw_text = ""
            bits = None
            wm_path = ""
            wm_size = (0, 0)
            if mode == 0:
                raw_text = self.free_raw_text.toPlainText()
                if not raw_text:
                    raise ValueError("自由水印文本不能为空")
            elif mode == 1:
                bits = self._parsed_free_bits()
            else:
                wm_path = self.free_wm_picker.get()
                if not wm_path or not Path(wm_path).exists():
                    raise ValueError("请选择水印图片")
                with Image.open(wm_path) as wm:
                    wm_size = (wm.width, wm.height)
            custom = self.free_custom_radio.isChecked()
            carrier_path = self.free_carrier.get() if custom else ""
            if custom and not carrier_path:
                raise ValueError("请选择已有图片")
            w = int(self.free_w_spin.value())
            h = int(self.free_h_spin.value())
        except Exception as exc:  # noqa: BLE001
            self._write_info(f"参数错误：{exc}", "error")
            self.toast(f"参数错误：{exc}", "error")
            return

        def worker():
            if custom:
                carrier = load_image(carrier_path)
            else:
                carrier = blind.create_blank_carrier_image(w, h)
            if mode == 0:
                out = blind.embed_raw_string(carrier, raw_text, opts)
                bit_count = blind.raw_string_bit_count(raw_text)
                extracted_text = raw_text
            elif mode == 1:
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

        self.free_gen_btn.setEnabled(False)
        self._free_gen_text = "正在生成自由水印…"
        started = self.run_task("生成自由水印", worker, on_success=self._on_free_generated,
                                on_error=self._on_free_generate_error, cancelable=False)
        if not started:
            self.free_gen_btn.setEnabled(True)

    def _on_free_generated(self, info: dict) -> None:
        self.free_gen_btn.setEnabled(True)
        try:
            self.preview.set_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        self.free_extract_picker.set(info["path"], notify=False)
        mode = info["mode"]
        mode_name = {0: "原始字符串", 1: "比特流", 2: "水印图片"}[mode]
        if mode == 0:
            self.free_extract_raw_bits_edit.setText(str(info["bit_count"]))
        elif mode == 1:
            self.free_extract_bits_count_edit.setText(str(info["bit_count"]))
        else:
            self.free_extract_w_edit.setText(str(info["wm_size"][0]))
            self.free_extract_h_edit.setText(str(info["wm_size"][1]))
        self._free_gen_text = info["path"]
        self._write_info(
            f"自由水印生成成功（{mode_name}）\n输出：{info['path']}\n尺寸：{info['size'][0]} × {info['size'][1]}\n"
            f"嵌入比特数：{info['bit_count']}\n提取参数已自动填入下方",
            "success",
            details=[("输出路径", info["path"]), ("尺寸", f"{info['size'][0]} × {info['size'][1]}"),
                     ("嵌入比特数", str(info["bit_count"])), ("模式", mode_name)],
        )
        self.log(f"自由水印已生成（{mode_name}，{info['bit_count']} 比特）：{info['path']}")
        try:
            self.app.set_current_image(info["path"])
        except Exception:  # noqa: BLE001
            pass
        self.app.emit("result", "blind_free_generate", info)

    def _on_free_generate_error(self, exc: Exception, tb: str) -> None:
        self.free_gen_btn.setEnabled(True)
        msg = getattr(exc, "message", str(exc))
        self._free_gen_text = f"生成失败：{msg}"
        self._write_info(f"生成失败：{msg}", "error")
        self.log(f"自由水印生成失败：{msg}\n{tb}")
        self.toast(f"生成失败：{msg}", "error")

    def _run_free_extract(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        path = self.free_extract_picker.get()
        if not path or not Path(path).exists():
            self._write_info("请选择要提取的图片路径", "error")
            self.toast("请选择要提取的图片路径", "warning")
            return
        mode = self.free_mode_stack.currentIndex()
        try:
            opts = self._blind_options()
            if mode == 0:
                raw_bits = int(self.free_extract_raw_bits_edit.text().strip())
                if raw_bits <= 0:
                    raise ValueError("文本 bitCount 必须大于 0")
            elif mode == 1:
                i_bits = int(self.free_extract_bits_count_edit.text().strip())
                if i_bits <= 0:
                    raise ValueError("比特流 bitCount 必须大于 0")
            else:
                iw = int(self.free_extract_w_edit.text().strip())
                ih = int(self.free_extract_h_edit.text().strip())
                if iw <= 0 or ih <= 0:
                    raise ValueError("水印图片宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self._write_info(f"参数错误：{exc}", "error")
            self.toast(f"参数错误：{exc}", "error")
            return

        def worker():
            img = Image.open(path)
            img.load()
            if mode == 0:
                res = blind.extract_raw_result(img, raw_bits, opts)
                return {"mode": 0, "raw": res}
            if mode == 1:
                res = blind.extract_raw_result(img, i_bits, opts)
                return {"mode": 1, "raw": res}
            wm = blind.extract_watermark_image(img, iw, ih, opts)
            return {"mode": 2, "image": wm}

        self.free_extract_btn.setEnabled(False)
        self.run_task("提取自由水印", worker, on_success=self._on_free_extracted,
                      on_error=self._on_free_extract_failed, cancelable=False)

    def _on_free_extracted(self, data: dict) -> None:
        self.free_extract_btn.setEnabled(True)
        try:
            self.preview.set_image(self.free_extract_picker.get())
        except Exception:  # noqa: BLE001
            pass
        if data["mode"] == 2:
            wm = data["image"]
            self._last_free_image = wm
            self._write_info(
                f"已提取水印图片：{wm.width} × {wm.height}（灰度图），可点击“保存提取的水印图片…”保存",
                "success",
                details=[("水印宽", str(wm.width)), ("水印高", str(wm.height))],
            )
            self.log(f"自由水印图片提取成功：{wm.width}×{wm.height}")
            self.toast("水印图片提取成功", "success")
            return
        res = data["raw"]
        if data["mode"] == 0:
            text = res.text
            if text is None:
                self._on_free_extract_failed(RuntimeError("提取到的比特流不是合法 UTF-8 文本"), "")
                return
            display = text
            mode_name = "原始字符串"
        else:
            display = "".join("1" if (int(b) & 1) else "0" for b in res.bits)
            mode_name = "比特流"
        self._free_gen_text = display
        self._write_info(
            display,
            "success",
            details=[("模式", mode_name), ("bit_count", str(res.bit_count)),
                     ("block_count", str(res.block_count)), ("confidence", f"{res.confidence:.4f}"),
                     ("结果字节数", str(len(display.encode("utf-8"))))],
        )
        self.log(f"自由水印提取成功（{mode_name}）：{res.bit_count} 比特")
        self.toast("自由水印提取成功", "success")
        self.app.emit("result", "blind_free_extract", res.json_dict())

    def _on_free_extract_failed(self, exc: Exception, tb: str) -> None:
        self.free_extract_btn.setEnabled(True)
        msg = getattr(exc, "message", str(exc))
        self._free_gen_text = f"提取失败：{msg}"
        self._write_info(f"提取失败：{msg}", "error")
        self.log(f"自由水印提取失败：{msg}\n{tb}")
        self.toast(f"提取失败：{msg}", "error")

    def _save_free_extracted_image(self) -> None:
        if self._last_free_image is None:
            self.toast("尚无可保存的提取水印图片，请先在水印图片模式执行提取", "warning")
            return
        base = str(self.config.get("default_output_dir", "") or "") or str(Path.home())
        path, _ = QFileDialog.getSaveFileName(self, "保存提取的水印图片",
                                              str(Path(base) / "extracted_watermark.png"),
                                              "PNG 图片 (*.png);;所有文件 (*)")
        if not path:
            return
        try:
            saved = save_image_smart(self._last_free_image, path)
            self.log(f"提取的水印图片已保存：{saved}")
            self.toast("已保存提取的水印图片", "success")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"保存失败：{exc}", "error")

    # ------------------------------------------------------------------ 小工具与快捷键
    def _copy_text(self, text: str) -> None:
        value = (text or "").strip()
        if not value:
            value = self.info_text.toPlainText().strip()
        if not value:
            self.toast("暂无可复制的结果", "warning")
            return
        copy_to_clipboard(self, value)
        self.toast("已复制到剪贴板", "success")
        self.log("已复制到剪贴板")

    def _copy_current_info(self) -> None:
        text = self.info_panel.summary()
        if not text.strip():
            self.toast("暂无可复制的结果", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制结果到剪贴板", "success")
        self.log("已复制到剪贴板")

    def _open_dir(self, path: str) -> None:
        if path:
            open_path_external(Path(path).expanduser().parent)
        else:
            self.toast("尚未设置输出路径", "warning")

    def primary_action(self) -> None:
        if self.notebook.currentIndex() == 0:
            self._run_fixed_extract()
        else:
            self._run_free_extract()

    def focus_primary_path(self) -> bool:
        if self.notebook.currentIndex() == 0:
            self.fixed_extract_picker.focus_entry()
        else:
            self.free_extract_picker.focus_entry()
        return True
