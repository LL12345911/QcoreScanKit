"""提取水印页签：自动、仅盲水印、仅标准 DCT 三种模式与盲水印高级参数。"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Optional

import numpy as np
from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtGui import QImage, QPixmap
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QFileDialog, QGridLayout, QGroupBox, QHBoxLayout, QLabel,
    QLineEdit, QSpinBox, QVBoxLayout, QWidget,
)

from .. import blind, watermark
from .._image import load_image, rotate_quarter_rgba
from ..errors import BlindWatermarkOptions, WatermarkResult
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, copy_to_clipboard,
    first_image_path, make_button, make_label, make_scroll_body, set_active, set_label_kind,
)

MODE_LABELS = ("自动（DCT → 盲水印/扩展）", "仅抗攻击盲水印（固定帧）", "仅标准 DCT（含旋转回退）", "多层提取（标准 DCT + 抗攻击盲水印）")

TIP_TEXT = (
    "提示\n"
    "• 自动模式会先尝试标准 DCT，再回退到抗攻击盲水印/扩展帧。\n"
    "• 仅标准 DCT 模式会自动尝试 0°/90°/180°/270° 四个方向。\n"
    "• 自动模式可勾选“几何搜索兜底”处理 ±5° 小角度旋转 / 裁剪 / 留白 / 缩放；也可先到“几何恢复”页处理。\n"
    "• 多层提取可同时取回同图叠加的标准 DCT 层与抗攻击盲水印层。\n"
    "• 勾选“置信图/篡改定位”会输出逐 8×8 瓦片一致度与低置信连通区域。\n"
    "• 快捷键：Cmd/Ctrl+Enter 执行提取，Cmd/Ctrl+L 聚焦图片路径。"
)


class ExtractTab(BaseTab):
    title = "提取水印"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._last_result: Optional[dict[str, Any]] = None
        self._last_info: dict[str, Any] = {}
        self._last_free_image: Optional[Image.Image] = None
        self._last_free_bytes: Optional[bytes] = None
        self._building = True
        self._build_ui()
        self._load_config()
        self._building = False
        self._toggle_adv()
        self._sync_free_extract_controls()
        self._apply_default_hint()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        self.top_grid = QGridLayout()
        self.top_grid.setHorizontalSpacing(12)
        self.top_grid.setVerticalSpacing(10)
        self._top_narrow: Optional[bool] = None

        left_card = Card("待检测图片与提取模式")
        self.image_picker = PathPicker(left_card, "图片路径", mode="open",
                                       on_change=self._on_path_changed,
                                       placeholder="选择图片，或直接拖拽图片到窗口")
        left_card.body.addWidget(self.image_picker)

        row1 = QHBoxLayout()
        self.choose_btn = make_button("选择并预览", "secondary", self._choose_image)
        self.run_btn = make_button("提取水印", "primary", self._run_extract)
        row1.addWidget(self.choose_btn)
        row1.addWidget(self.run_btn)
        row1.addStretch(1)
        left_card.body.addLayout(row1)

        mode_row = QHBoxLayout()
        mode_row.addWidget(make_label("提取模式", "muted"))
        self.mode = QComboBox()
        self.mode.addItems(MODE_LABELS)
        self.mode.setMinimumWidth(280)
        self.mode.currentIndexChanged.connect(self._on_mode_changed)
        mode_row.addWidget(self.mode, 1)
        left_card.body.addLayout(mode_row)

        ext_opt_row = QHBoxLayout()
        ext_opt_row.setSpacing(16)
        self.geometry_search_cb = QCheckBox("几何搜索兜底（±5° / 裁剪 / 留白 / 缩放）")
        self.geometry_search_cb.setToolTip("在常规提取失败后执行小角度旋转与自动裁剪恢复，耗时更长")
        self.confidence_cb = QCheckBox("置信图 / 篡改定位")
        self.confidence_cb.setToolTip("对固定帧盲水印输出逐块置信度、低置信比例与可疑篡改区域")
        self.channel_adaptive_cb = QCheckBox("逐通道自适应解码（实验）")
        self.channel_adaptive_cb.setToolTip("固定帧盲水印常规候选全部失败后，追加 Y/U/V 逐通道与融合候选")
        ext_opt_row.addWidget(self.geometry_search_cb)
        ext_opt_row.addWidget(self.confidence_cb)
        ext_opt_row.addWidget(self.channel_adaptive_cb)
        ext_opt_row.addStretch(1)
        left_card.body.addLayout(ext_opt_row)

        self.show_adv = QCheckBox("显示盲水印高级参数")
        self.show_adv.toggled.connect(self._toggle_adv)
        left_card.body.addWidget(self.show_adv)

        self.adv_frame = QGroupBox("盲水印高级参数")
        adv_layout = QGridLayout(self.adv_frame)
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
        self.pwd_image_edit.setMaximumWidth(110)
        self.pwd_wm_edit = QLineEdit("1")
        self.pwd_wm_edit.setMaximumWidth(110)
        adv_layout.addWidget(make_label("d1（8..128）", "muted"), 0, 0)
        adv_layout.addWidget(self.d1_spin, 0, 1)
        adv_layout.addWidget(make_label("d2（0..64）", "muted"), 0, 2)
        adv_layout.addWidget(self.d2_spin, 0, 3)
        adv_layout.addWidget(make_label("passwordImage", "muted"), 1, 0)
        adv_layout.addWidget(self.pwd_image_edit, 1, 1)
        adv_layout.addWidget(make_label("passwordWatermark", "muted"), 1, 2)
        adv_layout.addWidget(self.pwd_wm_edit, 1, 3)
        flags_row = QHBoxLayout()
        flags_row.setSpacing(18)
        self.fast_mode_cb = QCheckBox("fastMode 快速模式")
        self.luma_only_cb = QCheckBox("lumaOnly 仅亮度")
        self.adaptive_cb = QCheckBox("adaptiveStrength 自适应强度")
        self.visibility_cb = QCheckBox("visibilityOptimized")
        self.texture_vis_cb = QCheckBox("textureVisibility")
        self.frame_ecc_cb = QCheckBox("frameEcc")
        self.saturation_cb = QCheckBox("saturationHeadroom")
        self.highlight_cb = QCheckBox("highlightHeadroom")
        self.downscale_cb = QCheckBox("downscaleRobust")
        for cb in (self.fast_mode_cb, self.luma_only_cb, self.adaptive_cb):
            flags_row.addWidget(cb)
        flags_row.addStretch(1)
        adv_layout.addLayout(flags_row, 2, 0, 1, 4)
        flags_row2 = QHBoxLayout()
        flags_row2.setSpacing(18)
        for cb in (self.visibility_cb, self.texture_vis_cb, self.frame_ecc_cb):
            flags_row2.addWidget(cb)
        flags_row2.addStretch(1)
        adv_layout.addLayout(flags_row2, 3, 0, 1, 4)
        flags_row3 = QHBoxLayout()
        flags_row3.setSpacing(18)
        for cb in (self.saturation_cb, self.highlight_cb, self.downscale_cb):
            flags_row3.addWidget(cb)
        flags_row3.addStretch(1)
        adv_layout.addLayout(flags_row3, 4, 0, 1, 4)
        left_card.body.addWidget(self.adv_frame)

        self.adv_desc = make_label("固定帧盲水印高级参数仅在“仅抗攻击盲水印”或自动回退时生效。", "hint")
        self.adv_desc.setWordWrap(True)
        left_card.body.addWidget(self.adv_desc)

        # 自由水印（水印图片 / 二进制文件）：与固定帧模式独立，参数由“生成水印”页自动带入。
        self.free_extract_box = QGroupBox("自由水印提取（水印图片 / 二进制文件）")
        free_layout = QVBoxLayout(self.free_extract_box)
        free_layout.setContentsMargins(12, 14, 12, 10)
        free_layout.setSpacing(8)
        free_note = make_label(
            "与 blind_watermark 的 mode=img / mode=bit 对应：水印图片按宽高还原灰度图，"
            "二进制按 bitCount 还原原始字节；需使用与嵌入时一致的 d1/d2/密码等高级参数。",
            "hint",
        )
        free_note.setWordWrap(True)
        free_layout.addWidget(free_note)
        free_kind_row = QHBoxLayout()
        free_kind_row.addWidget(make_label("自由水印类型", "muted"))
        self.free_extract_kind = QComboBox()
        self.free_extract_kind.addItems(["水印图片（还原灰度水印图）", "二进制文件（还原原始字节）"])
        self.free_extract_kind.currentIndexChanged.connect(self._sync_free_extract_controls)
        free_kind_row.addWidget(self.free_extract_kind, 1)
        free_layout.addLayout(free_kind_row)

        self.free_wm_size_widget = QWidget()
        wm_size_row = QHBoxLayout(self.free_wm_size_widget)
        wm_size_row.setContentsMargins(0, 0, 0, 0)
        wm_size_row.addWidget(make_label("水印宽", "muted"))
        self.free_wm_w_spin = QSpinBox()
        self.free_wm_w_spin.setRange(1, 16384)
        self.free_wm_w_spin.setValue(16)
        wm_size_row.addWidget(self.free_wm_w_spin)
        wm_size_row.addWidget(make_label("高", "muted"))
        self.free_wm_h_spin = QSpinBox()
        self.free_wm_h_spin.setRange(1, 16384)
        self.free_wm_h_spin.setValue(16)
        wm_size_row.addWidget(self.free_wm_h_spin)
        wm_size_row.addStretch(1)
        free_layout.addWidget(self.free_wm_size_widget)

        self.free_bits_widget = QWidget()
        bits_row = QHBoxLayout(self.free_bits_widget)
        bits_row.setContentsMargins(0, 0, 0, 0)
        bits_row.addWidget(make_label("bitCount", "muted"))
        self.free_bits_spin = QSpinBox()
        self.free_bits_spin.setRange(1, 2_000_000_000)
        self.free_bits_spin.setValue(64)
        bits_row.addWidget(self.free_bits_spin)
        bits_row.addStretch(1)
        free_layout.addWidget(self.free_bits_widget)

        self.free_extract_status_label = make_label("可直接点击“提取自由水印”；参数会从生成页自动带入。", "hint")
        self.free_extract_status_label.setWordWrap(True)
        free_layout.addWidget(self.free_extract_status_label)

        free_row = QHBoxLayout()
        self.free_extract_btn = make_button("提取自由水印", "secondary", self._run_free_extract)
        self.free_save_img_btn = make_button("保存水印图片…", "secondary", self._save_free_image)
        self.free_save_bytes_btn = make_button("保存二进制数据…", "secondary", self._save_free_bytes)
        set_active(self.free_save_img_btn, False)
        set_active(self.free_save_bytes_btn, False)
        free_row.addWidget(self.free_extract_btn)
        free_row.addWidget(self.free_save_img_btn)
        free_row.addWidget(self.free_save_bytes_btn)
        free_row.addStretch(1)
        free_layout.addLayout(free_row)

        self.free_wm_preview = QLabel("")
        self.free_wm_preview.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.free_wm_preview.setMinimumHeight(80)
        self.free_wm_preview.setMaximumHeight(180)
        self.free_wm_preview.setVisible(False)
        free_layout.addWidget(self.free_wm_preview)
        left_card.body.addWidget(self.free_extract_box)
        left_card.body.addStretch(1)

        right_card = Card("图片预览")
        self.preview = ImagePreview(right_card, min_height=260)
        self.preview.setMinimumWidth(300)
        right_card.body.addWidget(self.preview)
        tip = make_label(TIP_TEXT, "muted")
        tip.setWordWrap(True)
        right_card.body.addWidget(tip)

        self.left_card = left_card
        self.right_card = right_card
        body.addLayout(self.top_grid)
        self._apply_responsive_top(self.width())

        # 结果区
        self.result_panel = ResultPanel(self, height=170, show_copy=False,
                                        placeholder="提取结果将显示在这里")
        self.result_text = self.result_panel.text_edit
        body.addWidget(self.result_panel)

        action_row = QHBoxLayout()
        action_row.setSpacing(8)
        self.copy_text_btn = make_button("复制提取文本", "secondary", self._copy_result)
        self.copy_json_btn = make_button("复制结果 JSON", "secondary", self._copy_json)
        self.save_json_btn = make_button("保存结果 JSON…", "secondary", self._save_json)
        self.clear_btn = make_button("清空结果", "secondary", self._clear_result)
        self.recovery_btn = make_button("去几何恢复页", "ghost", lambda: self.app._select_tab("recovery"))
        self.attack_btn = make_button("去攻击模拟页", "ghost", lambda: self.app._select_tab("attack"))
        for btn in (self.copy_text_btn, self.copy_json_btn, self.save_json_btn, self.clear_btn):
            action_row.addWidget(btn)
        action_row.addStretch(1)
        action_row.addWidget(self.recovery_btn)
        action_row.addWidget(self.attack_btn)
        body.addLayout(action_row)
        self.jump_row = action_row

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        if hasattr(self, "top_grid"):
            self._apply_responsive_top(event.size().width())

    def _apply_responsive_top(self, width: int) -> None:
        """窄窗口时把预览卡移到左侧卡片下方，避免右侧内容被裁切。"""
        narrow = width < 1000
        if self._top_narrow == narrow:
            return
        self._top_narrow = narrow
        grid = self.top_grid
        grid.removeWidget(self.left_card)
        grid.removeWidget(self.right_card)
        if narrow:
            grid.addWidget(self.left_card, 0, 0)
            grid.addWidget(self.right_card, 1, 0)
            grid.setColumnStretch(0, 1)
            grid.setColumnStretch(1, 0)
        else:
            grid.addWidget(self.left_card, 0, 0, Qt.AlignmentFlag.AlignTop)
            grid.addWidget(self.right_card, 0, 1)
            grid.setColumnStretch(0, 3)
            grid.setColumnStretch(1, 2)

    def _apply_default_hint(self) -> None:
        self.result_panel.set_hint("选择图片后点击“提取水印”（快捷键 Cmd/Ctrl + Enter），结果将显示在这里。")

    def _load_config(self) -> None:
        section = self.config.section("extract") or {}
        try:
            mode = int(section.get("mode", 0))
            if 0 <= mode <= len(MODE_LABELS) - 1:
                self.mode.setCurrentIndex(mode)
        except Exception:  # noqa: BLE001
            pass

    def on_settings_reset(self) -> None:
        self._load_config()
        self._sync_mode_controls()

    def _on_mode_changed(self, _index: int) -> None:
        self._sync_mode_controls()
        if self._building:
            return
        self._save_mode_config()

    def _save_mode_config(self) -> None:
        section = self.config.section("extract") or {}
        section["mode"] = int(self.mode.currentIndex())
        self.config.set("extract", section)

    def _toggle_adv(self, *_args) -> None:
        self._sync_mode_controls()

    def _sync_mode_controls(self) -> None:
        """按提取模式只显示当前模式适用的控件，其余隐藏并禁用。"""
        mode = int(self.mode.currentIndex())
        blind_mode = mode in (0, 1)
        set_active(self.geometry_search_cb, mode == 0)
        set_active(self.confidence_cb, blind_mode)
        set_active(self.channel_adaptive_cb, blind_mode)
        set_active(self.show_adv, blind_mode)
        set_active(self.adv_desc, blind_mode)
        self.adv_frame.setVisible(bool(blind_mode and self.show_adv.isChecked()))

    def _sync_free_extract_controls(self, *_args) -> None:
        """按自由水印类型显隐水印宽高 / bitCount 输入行与结果保存按钮。"""
        kind = int(self.free_extract_kind.currentIndex())
        set_active(self.free_wm_size_widget, kind == 0)
        set_active(self.free_bits_widget, kind == 1)
        self._sync_free_result_buttons()

    def _sync_free_result_buttons(self) -> None:
        kind = int(self.free_extract_kind.currentIndex())
        set_active(self.free_save_img_btn,
                   kind == 0 and self._last_free_image is not None and not self.app.busy)
        set_active(self.free_save_bytes_btn,
                   kind == 1 and self._last_free_bytes is not None and not self.app.busy)

    def set_free_extract_hint(self, kind: int, wm_size: tuple[int, int] = (0, 0),
                              bit_count: int = 0, source: str = "", mode_name: str = "") -> None:
        """由“生成水印”页调用：自动切换自由水印类型、填入参数并载入输出图片。"""
        is_image = int(kind) == 1
        self.free_extract_kind.setCurrentIndex(0 if is_image else 1)
        if is_image and wm_size[0] > 0 and wm_size[1] > 0:
            self.free_wm_w_spin.setValue(int(wm_size[0]))
            self.free_wm_h_spin.setValue(int(wm_size[1]))
        if not is_image and bit_count > 0:
            self.free_bits_spin.setValue(int(bit_count))
        if is_image:
            self.free_extract_status_label.setText(
                f"已自动带入水印图片尺寸 {self.free_wm_w_spin.value()} × {self.free_wm_h_spin.value()}，"
                "点击“提取自由水印”即可还原灰度水印图。"
            )
        else:
            self.free_extract_status_label.setText(
                f"已自动带入 bitCount = {self.free_bits_spin.value()}，"
                "点击“提取自由水印”即可还原原始二进制数据。"
            )
        if source:
            self.image_picker.set(source)
        self._sync_free_extract_controls()

    def _run_free_extract(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        path = self.image_picker.get()
        if not path:
            self.image_picker.set_error("请先选择一张图片")
            self.toast("请先选择一张图片", "warning")
            return
        if not Path(path).exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self.toast("图片不存在", "error")
            return
        self.image_picker.clear_error()
        kind = int(self.free_extract_kind.currentIndex())
        try:
            opts = self._blind_options()
            if kind == 0:
                wm_w = int(self.free_wm_w_spin.value())
                wm_h = int(self.free_wm_h_spin.value())
                if wm_w <= 0 or wm_h <= 0:
                    raise ValueError("水印图片宽高必须大于 0")
                bit_count = int(wm_w * wm_h)
            else:
                wm_w = wm_h = 0
                bit_count = int(self.free_bits_spin.value())
                if bit_count <= 0:
                    raise ValueError("bitCount 必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self.result_panel.set_hint(str(exc))
            self.toast(str(exc), "error")
            return

        def worker():
            img = Image.open(path)
            img.load()
            if kind == 0:
                wm = blind.extract_watermark_image(img, wm_w, wm_h, opts)
                return {"kind": "image", "image": wm, "wm_size": (wm_w, wm_h),
                        "bit_count": bit_count}
            data = blind.extract_bytes(img, bit_count, opts)
            return {"kind": "binary", "bytes": data, "bit_count": bit_count}

        set_active(self.free_extract_btn, False)
        self.free_save_img_btn.setVisible(False)
        self.free_save_bytes_btn.setVisible(False)
        self._last_free_image = None
        self._last_free_bytes = None
        self.free_wm_preview.setVisible(False)
        self.result_panel.set_status("busy", "正在提取自由水印…")
        started = self.run_task("提取自由水印", worker, on_success=self._on_free_extracted,
                                on_error=self._on_free_extract_error, cancelable=False)
        if not started:
            self._refresh_run_button()

    def _on_free_extracted(self, data: dict) -> None:
        self._refresh_run_button()
        if data["kind"] == "image":
            wm: Image.Image = data["image"]
            self._last_free_image = wm
            self._last_free_bytes = None
            gray = np.asarray(wm.convert("L"), dtype=np.uint8)
            if gray.ndim == 2 and gray.size > 0:
                h, w = gray.shape
                qimg = QImage(gray.data, w, h, int(gray.strides[0]),
                              QImage.Format.Format_Grayscale8).copy()
                self.free_wm_preview.setPixmap(QPixmap.fromImage(qimg))
                self.free_wm_preview.setVisible(True)
            wm_w, wm_h = data["wm_size"]
            self._last_result = {"mode": "free_image"}
            self._last_info = {"kind": "image", "width": wm_w, "height": wm_h,
                               "bit_count": data["bit_count"]}
            self.result_panel.set_status("success", f"自由水印提取成功（水印图片 {wm_w} × {wm_h}）")
            self.result_panel.set_note("")
            self.result_panel.set_result(
                f"已还原灰度水印图片：{wm_w} × {wm_h}\n可点击“保存水印图片…”导出 PNG。"
            )
            self.result_panel.set_details([
                ("识别模式", "自由水印·水印图片（mode=img）"),
                ("水印尺寸", f"{wm_w} × {wm_h}"),
                ("嵌入比特数", str(data["bit_count"])),
            ])
            self.result_panel.set_hint("下一步：点击“保存水印图片…”保存还原的灰度水印图。")
            self.log(f"自由水印图片提取成功：{wm_w}×{wm_h}")
            self.toast("水印图片提取成功", "success")
        else:
            raw = bytes(data["bytes"])
            self._last_free_image = None
            self._last_free_bytes = raw
            self.free_wm_preview.setVisible(False)
            self._last_result = {"mode": "free_binary"}
            self._last_info = {"kind": "binary", "bytes": len(raw), "bit_count": data["bit_count"],
                               "hex": raw.hex()}
            preview_hex = raw[:128].hex() + ("…" if len(raw) > 128 else "")
            self.result_panel.set_status("success", f"自由水印提取成功（二进制 {len(raw)} 字节）")
            self.result_panel.set_note("")
            self.result_panel.set_result(
                f"已还原二进制数据：{len(raw)} 字节（{data['bit_count']} 比特）\nHEX（前 128 字节）：{preview_hex}"
            )
            self.result_panel.set_details([
                ("识别模式", "自由水印·二进制文件（mode=bit）"),
                ("字节数", str(len(raw))),
                ("bitCount", str(data["bit_count"])),
                ("HEX", raw.hex() if len(raw) <= 64 else preview_hex),
            ])
            self.result_panel.set_hint("下一步：点击“保存二进制数据…”导出原始文件。")
            self.log(f"自由水印二进制提取成功：{len(raw)} 字节（{data['bit_count']} 比特）")
            self.toast("二进制数据提取成功", "success")
        self._sync_free_extract_controls()

    def _on_free_extract_error(self, exc: Exception, tb: str) -> None:
        self._refresh_run_button()
        msg = getattr(exc, "message", str(exc))
        self.result_panel.set_status("error", "自由水印提取失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(msg)
        self.result_panel.set_details([("错误类型", type(exc).__name__),
                                       ("错误码", str(getattr(exc, "code", "无")))])
        self.result_panel.set_hint("请确认自由水印类型、水印宽高 / bitCount 与嵌入时一致；水印图片/二进制需使用与嵌入时相同的 d1、d2、passwordImage、passwordWatermark 及画质开关。")
        self.log(f"自由水印提取失败：{msg}\n{tb}")
        self.toast(f"自由水印提取失败：{msg}", "error")
        self._sync_free_result_buttons()

    def _save_free_image(self) -> None:
        if self._last_free_image is None:
            self.toast("尚无可保存的水印图片", "warning")
            return
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("save") or ""
        path, _ = QFileDialog.getSaveFileName(
            self, "保存还原的水印图片", initial or str(Path.home() / "watermark_restored.png"),
            "PNG 图片 (*.png);;所有文件 (*)")
        if not path:
            return
        if not Path(path).suffix:
            path += ".png"
        try:
            self._last_free_image.convert("L").save(path)
            self.toast("水印图片已保存", "success")
            self.log(f"还原的水印图片已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"保存失败：{exc}", "error")

    def _save_free_bytes(self) -> None:
        if self._last_free_bytes is None:
            self.toast("尚无可保存的二进制数据", "warning")
            return
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("save") or ""
        path, _ = QFileDialog.getSaveFileName(
            self, "保存还原的二进制数据", initial or str(Path.home() / "watermark_restored.bin"),
            "二进制文件 (*.bin);;所有文件 (*)")
        if not path:
            return
        try:
            Path(path).write_bytes(self._last_free_bytes)
            self.toast("二进制数据已保存", "success")
            self.log(f"还原的二进制数据已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"保存失败：{exc}", "error")

    # ------------------------------------------------------------------ 图片
    def on_drop_paths(self, paths: list[str]) -> bool:
        image = first_image_path(paths)
        if not image:
            self.toast("提取页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        self.image_picker.set(image)
        self._load_preview(image, from_user=True)
        self.toast(f"已载入拖入图片：{Path(image).name}", "success")
        self.log(f"拖入待检测图片：{image}")
        return True

    def _choose_image(self) -> None:
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("image") or ""
        path, _ = QFileDialog.getOpenFileName(
            self, "选择待检测图片", initial or str(Path.home()),
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic);;所有文件 (*)")
        if path:
            self.image_picker.set(path)
            self._load_preview(path, from_user=True)
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "image")

    def _clear_preview_keep_chip(self, message: str) -> None:
        old = self.preview.current_source()
        self.preview.clear(message)
        if old and hasattr(self.app, "clear_current_image"):
            try:
                self.app.clear_current_image(str(old))
            except Exception:  # noqa: BLE001
                pass

    def _on_path_changed(self, path: str) -> None:
        if not path:
            self.image_picker.clear_error()
            self._clear_preview_keep_chip("请选择待检测图片")
            self._reset_result_state()
            return
        candidate = Path(path).expanduser()
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self._clear_preview_keep_chip("图片不存在或路径无效")
            self._reset_result_state()
            return
        if not candidate.is_file():
            self.image_picker.set_error("路径不是文件")
            self._clear_preview_keep_chip("路径不是文件")
            self._reset_result_state()
            return
        self.image_picker.clear_error()
        self._load_preview(path, from_user=False)

    def _load_preview(self, path: str, from_user: bool) -> None:
        if not path or not Path(path).exists():
            return
        try:
            self.preview.set_image(path)
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片无法打开：{exc}")
            return
        if from_user:
            try:
                self.app.set_current_image(path)
            except Exception:  # noqa: BLE001
                pass
        self.app.emit("image_loaded", path)

    def on_current_image_changed(self, path: str) -> None:
        try:
            if Path(path).exists() and self.image_picker.get() != path:
                self.image_picker.set(path)
                self._load_preview(path, from_user=False)
        except Exception:  # noqa: BLE001
            pass

    # ------------------------------------------------------------------ 参数
    def _blind_options(self) -> BlindWatermarkOptions:
        d1 = float(self.d1_spin.value())
        d2 = float(self.d2_spin.value())
        if not (8.0 <= d1 <= 128.0):
            raise ValueError("d1 需在 8..128 之间")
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
            visibility_optimized=bool(self.visibility_cb.isChecked()),
            texture_visibility=bool(self.texture_vis_cb.isChecked()),
            frame_ecc=bool(self.frame_ecc_cb.isChecked()),
            saturation_headroom=bool(self.saturation_cb.isChecked()),
            highlight_headroom=bool(self.highlight_cb.isChecked()),
            downscale_robust=bool(self.downscale_cb.isChecked()),
        )

    # ------------------------------------------------------------------ 提取
    def primary_action(self) -> None:
        self._run_extract()

    def _run_extract(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        path = self.image_picker.get()
        if not path:
            self.image_picker.set_error("请先选择一张图片")
            self.toast("请先选择一张图片", "warning")
            return
        if not Path(path).exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self.toast("图片不存在", "error")
            return
        self.image_picker.clear_error()
        mode = self.mode.currentIndex()
        try:
            blind_opts = self._blind_options()
        except Exception as exc:  # noqa: BLE001
            self.result_panel.set_hint(str(exc))
            self.toast(str(exc), "error")
            return
        self._save_mode_config()
        set_active(self.run_btn, False)

        geometry = bool(self.geometry_search_cb.isChecked())
        want_confidence = bool(self.confidence_cb.isChecked())
        channel_adaptive = bool(self.channel_adaptive_cb.isChecked())

        def _confidence_payload(img):
            if not want_confidence:
                return None
            try:
                cmap = blind.extract_confidence_map(img, blind_opts)
                return cmap.json_dict() if cmap is not None else None
            except Exception:  # noqa: BLE001
                return None

        def worker():
            img = Image.open(path)
            img.load()
            if mode == 0:
                result = watermark.extract(img, error_on_failure=True, geometry_search=geometry,
                                           channel_adaptive=channel_adaptive)
                if result is None:
                    raise RuntimeError("未检测到有效水印")
                conf = _confidence_payload(img) if int(result.algorithm) == 1 else None
                return {"mode": "auto", "result": result, "blind": False, "confidence": conf}
            if mode == 1:
                res = blind.extract(img, blind_opts, channel_adaptive=channel_adaptive)
                if res is None:
                    raise RuntimeError("未检测到固定帧盲水印")
                return {"mode": "blind", "result": res, "blind": True,
                        "confidence": _confidence_payload(img)}
            if mode == 3:
                results = watermark.extract_layers(img)
                if not results:
                    raise RuntimeError("未检测到任何一层水印（标准 DCT / 抗攻击盲水印）")
                return {"mode": "layers", "results": results, "blind": False, "confidence": None}
            # 仅标准 DCT：原图 + 四方向旋转回退
            rgba = load_image(img)
            for turns in range(4):
                candidate = rotate_quarter_rgba(rgba, turns) if turns else rgba
                text, conf, blocks = watermark._decode_dct_pixels(candidate)  # noqa: SLF001
                if text:
                    result = WatermarkResult(text=text, confidence=conf, block_count=blocks,
                                             algorithm=0, frame_bits=0, extended=False)
                    return {"mode": "dct", "result": result, "blind": False, "confidence": None}
            raise RuntimeError("未检测到标准 DCT 水印")

        self.result_panel.set_status("busy", "正在提取水印…")
        started = self.run_task("提取水印", worker, on_success=self._on_success,
                                on_error=self._on_error, cancelable=False)
        if not started:
            self._refresh_run_button()
            self.result_panel.set_status("idle", "就绪")

    def _refresh_run_button(self) -> None:
        set_active(self.run_btn, not self.app.busy)
        set_active(self.free_extract_btn, not self.app.busy)
        self._sync_free_result_buttons()

    def _on_success(self, data: dict) -> None:
        self._refresh_run_button()
        self._last_result = data
        if data["mode"] == "layers":
            results = data["results"]
            lines = []
            meta = [("识别模式", "多层提取（标准 DCT + 抗攻击盲水印）")]
            for res in results:
                algo = "抗攻击盲水印" if int(res.algorithm) == 1 else "标准 DCT"
                lines.append(f"[{algo}] {res.text}")
                meta.append((algo, f"text={res.text} · confidence={res.confidence:.4f} · "
                                   f"frame_bits={res.frame_bits} · block_count={res.block_count}"))
            display = "\n".join(lines)
            self._last_info = {"results": [r.json_dict() for r in results]}
            self.result_panel.set_status("success", f"提取成功（{len(results)} 层）")
            self.result_panel.set_note("")
            self.result_panel.set_result(display)
            self.result_panel.set_details(meta)
            self.result_panel.set_hint("下一步：可复制提取文本、复制/保存结果 JSON 用于审计。")
            self.log(f"多层水印提取成功：{len(results)} 层")
            self.toast("多层提取成功", "success")
            self.app.emit("result", "extract", data)
            return
        result = data["result"]
        self._last_info = {}
        text = result.text or ""
        confidence = data.get("confidence")
        if data["blind"]:
            meta = [
                ("识别模式", "仅抗攻击盲水印（固定帧）"),
                ("置信度", f"{result.confidence:.4f}（valid={result.valid}）"),
                ("帧信息", f"frame_bits={result.frame_bits} · block_count={result.block_count}"),
                ("载荷", f"{len(result.payload_data)} 字节 · hex {result.payload_data.hex()}"),
                ("文本长度", f"{len(text.encode('utf-8'))} 字节（UTF-8）"),
            ]
        else:
            algo = "抗攻击盲水印/扩展" if result.algorithm == 1 else "标准 DCT"
            meta = [
                ("识别模式", "自动（DCT → 盲水印/扩展）" if data["mode"] == "auto" else "仅标准 DCT"),
                ("算法", f"{algo}（algorithm={result.algorithm}）"),
                ("置信度", f"{result.confidence:.4f}（valid={result.valid}）"),
                ("帧信息", f"frame_bits={result.frame_bits} · block_count={result.block_count} · 扩展帧：{'是' if result.extended else '否'}"),
                ("文本长度", f"{len(text.encode('utf-8'))} 字节（UTF-8）"),
            ]
        if confidence:
            meta.append(("置信图", f"mean={confidence.get('mean_confidence')} · low_ratio={confidence.get('low_ratio')} · "
                                  f"置信等级={confidence.get('confidence_level')}"))
            meta.append(("可疑篡改区域", str(confidence.get("tampered_regions", []))))
        try:
            self._last_info = result.json_dict()
        except Exception:  # noqa: BLE001
            self._last_info = {"text": text}
        if confidence:
            self._last_info["confidence_map"] = confidence
        self.result_panel.set_status("success", "水印提取成功")
        self.result_panel.set_note("")
        self.result_panel.set_result(text, "（提取成功，但文本为空）")
        self.result_panel.set_details(meta)
        self.result_panel.set_hint("下一步：可复制提取文本、复制/保存结果 JSON 用于审计；图片被裁剪/变形可去“几何恢复”页。")
        self.log(f"提取成功：{len(text.encode('utf-8'))} 字节，来源模式={data['mode']}"
                 + (f"，置信图平均 {confidence.get('mean_confidence')}" if confidence else ""))
        self.toast("提取成功", "success")
        self.app.emit("result", "extract", data)

    def _on_error(self, exc: Exception, tb: str) -> None:
        self._refresh_run_button()
        code = getattr(exc, "code", None)
        msg = getattr(exc, "message", str(exc))
        self.result_panel.set_status("error", "水印提取失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(msg)
        self.result_panel.set_details([
            ("错误类型", type(exc).__name__),
            ("错误码", str(code) if code is not None else "无"),
        ])
        self.result_panel.set_hint("排查建议：确认图片为含水印的原图；若图片被裁剪、透视变形，或被整体缩放/带纯色填充角的小角度旋转，"
                                   "请先到“几何恢复”页对应模式处理后再提取。")
        self.log(f"提取失败：{msg}\n{tb}")
        self.toast(f"提取失败：{msg}", "error")

    # ------------------------------------------------------------------ 结果操作
    def _copy_result(self) -> None:
        text = self.result_text.toPlainText().strip()
        if not text:
            self.toast("暂无提取结果可复制", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制提取文本", "success")
        self.log("已复制提取文本到剪贴板")

    def _result_payload(self) -> dict:
        return {"source": self.image_picker.get(), "mode": self._last_result["mode"] if self._last_result else "",
                "result": self._last_info}

    def _copy_json(self) -> None:
        if not self._last_result:
            self.toast("暂无提取结果可复制", "warning")
            return
        copy_to_clipboard(self, json.dumps(self._result_payload(), ensure_ascii=False, indent=2))
        self.toast("已复制结果 JSON", "success")
        self.log("已复制提取结果 JSON 到剪贴板")

    def _reset_result_state(self) -> None:
        self._last_result = None
        self._last_info = {}
        self._last_free_image = None
        self._last_free_bytes = None
        self.free_wm_preview.clear()
        self.free_wm_preview.setVisible(False)
        self.result_text.clear()
        self.result_panel.set_details([])
        self.result_panel.set_status("idle", "就绪")
        self.result_panel.set_note("")
        self._apply_default_hint()
        self._sync_free_result_buttons()

    def _clear_result(self) -> None:
        self._reset_result_state()
        self.toast("已清空提取结果")

    def _save_json(self) -> None:
        if not self._last_result:
            self.toast("尚无提取结果", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("save") or ""
        env_dir = str(self.config.get("default_output_dir", "") or "")
        path, _ = QFileDialog.getSaveFileName(
            self, "保存提取结果 JSON", initial_dir or env_dir or str(Path.home()),
            "JSON (*.json);;所有文件 (*)")
        if not path:
            return
        try:
            Path(path).write_text(json.dumps(self._result_payload(), ensure_ascii=False, indent=2), encoding="utf-8")
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "save")
            self.toast("提取结果已保存", "success")
            self.log(f"提取结果已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            self.result_panel.set_hint(f"保存失败：{exc}")
            self.toast("保存提取结果失败", "error")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True
