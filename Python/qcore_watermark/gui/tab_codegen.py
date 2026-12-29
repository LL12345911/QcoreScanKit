"""码生成页签：二维码花式样式编辑器，以及一维码 / 二维矩阵码 / 水印码生成。"""

from __future__ import annotations

import time
from pathlib import Path
from typing import Any, Optional, Sequence, Tuple

from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QColor
from PySide6.QtWidgets import (
    QCheckBox, QColorDialog, QComboBox, QFileDialog, QFrame, QGridLayout, QHBoxLayout,
    QLabel, QLineEdit, QPushButton, QScrollArea, QSizePolicy, QSpinBox, QSplitter,
    QVBoxLayout, QWidget,
)

from ..barcode_gen import (
    CODE_KINDS, LinearBarcodeOptions, MatrixBarcodeOptions, generate_code_image,
)
from ..qrcode_gen import (
    ColorFill, QRCodeStyle, QRGenerateOptions, encode_qr, gradient, preset_style, solid,
)
from .common import (
    BaseTab, Card, ImagePreview, ResultPanel, copy_to_clipboard, make_button,
    make_label, make_text_edit, save_image_smart, show_error,
)

QR_PRESETS = [
    ("自定义样式", ""),
    ("经典黑白", "classic"),
    ("圆点风格", "rounded"),
    ("海洋蓝渐变", "ocean"),
    ("日落橙渐变", "sunset"),
    ("森林绿", "forest"),
    ("紫罗兰", "violet"),
    ("条码风格", "bars"),
    ("午夜暗色", "midnight"),
]

MODULE_SHAPES = [
    ("方形", "square"), ("圆角", "rounded"), ("圆形", "circle"),
    ("菱形", "diamond"), ("星形", "star"), ("横条", "bar"),
]
EYE_SHAPES = [("方形", "square"), ("圆角", "rounded"), ("圆形", "circle"), ("菱形", "diamond")]

LINEAR_KINDS = {"ean13", "upca", "code128", "code39", "itf", "codabar"}
MATRIX_KINDS = {"datamatrix", "pdf417", "aztec"}


def _rgba(color: Any) -> Tuple[int, int, int, int]:
    try:
        values = list(color)
        if len(values) == 3:
            return int(values[0]), int(values[1]), int(values[2]), 255
        return int(values[0]), int(values[1]), int(values[2]), int(values[3])
    except Exception:  # noqa: BLE001
        return 0, 0, 0, 255


def _hex(color: Any) -> str:
    r, g, b, _a = _rgba(color)
    return f"#{r:02X}{g:02X}{b:02X}"


class ColorButton(QPushButton):
    """颜色选择按钮：显示色块与十六进制值，点击弹出系统取色器。"""

    def __init__(self, color: Any = (0, 0, 0, 255), on_change: Any = None,
                 parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._color = _rgba(color)
        self._on_change = on_change
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFixedHeight(28)
        self.setMinimumWidth(76)
        self.setMaximumWidth(104)
        self.setSizePolicy(QSizePolicy.Policy.Preferred, QSizePolicy.Policy.Fixed)
        self.clicked.connect(self._pick)
        self._refresh()

    def color(self) -> Tuple[int, int, int, int]:
        return self._color

    def set_color(self, color: Any, notify: bool = False) -> None:
        rgba = _rgba(color)
        if rgba == self._color:
            return
        self._color = rgba
        self._refresh()
        if notify and callable(self._on_change):
            self._on_change()

    def _refresh(self) -> None:
        r, g, b, _a = self._color
        luminance = 0.299 * r + 0.587 * g + 0.114 * b
        foreground = "#111111" if luminance > 150 else "#FFFFFF"
        self.setText(_hex(self._color).upper())
        self.setStyleSheet(
            "QPushButton {"
            f" background-color: {_hex(self._color)}; color: {foreground};"
            " border: 1px solid rgba(120, 130, 150, 0.55); border-radius: 6px;"
            " padding: 2px 6px; font-weight: 600;"
            "}"
        )

    def _pick(self) -> None:
        r, g, b, _a = self._color
        picked = QColorDialog.getColor(QColor(r, g, b), self, "选择颜色")
        if picked.isValid():
            self.set_color((picked.red(), picked.green(), picked.blue(), 255), notify=True)


class CodeGenTab(BaseTab):
    title = "码生成"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._applying = False
        self._last_image: Optional[Any] = None
        self._last_info: dict[str, Any] = {}
        self._last_error = ""
        self._preview_timer = QTimer(self)
        self._preview_timer.setSingleShot(True)
        self._preview_timer.setInterval(180)
        self._preview_timer.timeout.connect(self.generate_preview)
        self._build_ui()
        self._apply_preset("classic")
        self._on_kind_changed()
        QTimer.singleShot(0, self.generate_preview)

    # ------------------------------------------------------------------ 控件工具
    @staticmethod
    def _spin(lo: int, hi: int, value: int, suffix: str = "", width: int = 78) -> QSpinBox:
        box = QSpinBox()
        box.setRange(lo, hi)
        box.setValue(value)
        if suffix:
            box.setSuffix(suffix)
        box.setMinimumWidth(width)
        box.setSizePolicy(QSizePolicy.Policy.Fixed, QSizePolicy.Policy.Fixed)
        return box

    def _grid(self) -> QGridLayout:
        grid = QGridLayout()
        grid.setContentsMargins(0, 0, 0, 0)
        grid.setHorizontalSpacing(10)
        grid.setVerticalSpacing(8)
        grid.setColumnStretch(1, 1)
        grid.setColumnStretch(3, 1)
        return grid

    @staticmethod
    def _cell(grid: QGridLayout, row: int, label: str, widget: QWidget,
              label_right: str = "", widget_right: Optional[QWidget] = None) -> None:
        grid.addWidget(make_label(label, "muted"), row, 0)
        grid.addWidget(widget, row, 1)
        if widget_right is not None:
            grid.addWidget(make_label(label_right, "muted"), row, 2)
            grid.addWidget(widget_right, row, 3)

    def _combo(self, items: Sequence[Tuple[str, Any]], current: Any = None) -> QComboBox:
        box = QComboBox()
        for text, data in items:
            box.addItem(text, data)
        if current is not None:
            idx = box.findData(current)
            if idx >= 0:
                box.setCurrentIndex(idx)
        box.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        return box

    # ------------------------------------------------------------------ 界面
    @staticmethod
    def _panel_scroll(content: QWidget) -> QScrollArea:
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setWidget(content)
        return scroll

    def _build_ui(self) -> None:
        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        # 左侧参数区独立滚动，右侧预览/结果保持可见，修改参数时无需来回滚动查找预览
        self.splitter = QSplitter(Qt.Orientation.Horizontal)
        self.splitter.setChildrenCollapsible(False)
        self.splitter.setHandleWidth(10)
        root.addWidget(self.splitter, 1)

        left_content = QWidget()
        left_content.setObjectName("tabContent")
        body = QVBoxLayout(left_content)
        self.body = body
        body.setContentsMargins(20, 14, 12, 18)
        body.setSpacing(12)

        # 编码类型与内容
        self.base_card = Card("编码内容")
        self.kind_combo = QComboBox()
        for key, label in CODE_KINDS:
            self.kind_combo.addItem(label, key)
        self.kind_combo.setCurrentIndex(max(0, self.kind_combo.findData("qrcode")))
        self.kind_combo.setMinimumWidth(180)
        self.kind_hint = make_label("", "hint")
        self.kind_hint.setWordWrap(True)
        kind_row = QHBoxLayout()
        kind_row.setSpacing(10)
        kind_row.addWidget(make_label("码类型", "muted"))
        kind_row.addWidget(self.kind_combo, 1)
        self.base_card.body.addLayout(kind_row)
        self.base_card.body.addWidget(self.kind_hint)
        self.content_edit = make_text_edit("输入要编码的文本、链接或数字…")
        self.content_edit.setMinimumHeight(72)
        self.content_edit.setMaximumHeight(130)
        self.content_edit.setPlainText("https://caroltech.cn/RoadDoctor/PatrolImgs")
        self.base_card.body.addWidget(self.content_edit)
        body.addWidget(self.base_card)

        # 二维码花式样式
        self.qr_card = Card("二维码样式")
        self.qr_card.body.addLayout(self._build_qr_preset_row())
        self.qr_card.body.addLayout(self._build_qr_shape_grid())
        self.qr_card.body.addLayout(self._build_qr_color_grid())
        self.qr_card.body.addLayout(self._build_qr_logo_rows())
        self.qr_card.body.addLayout(self._build_qr_encode_grid())
        body.addWidget(self.qr_card)

        # 其余码制参数
        self.other_card = Card("码制参数")
        self._other_grid = self._build_other_grid()
        self.other_card.body.addLayout(self._other_grid)
        body.addWidget(self.other_card)
        body.addStretch(1)
        self.left_scroll = self._panel_scroll(left_content)

        right_content = QWidget()
        right_content.setObjectName("tabContent")
        right_body = QVBoxLayout(right_content)
        right_body.setContentsMargins(12, 12, 20, 12)
        right_body.setSpacing(8)

        # 操作按钮固定在预览侧，生成后可立即保存/复制
        action_grid = QGridLayout()
        action_grid.setHorizontalSpacing(8)
        action_grid.setVerticalSpacing(6)
        self.generate_btn = make_button("生成并预览", "primary", self.generate_preview)
        self.save_btn = make_button("保存 PNG", "secondary", self._save_image)
        self.copy_code_btn = make_button("复制 Python 代码", "ghost", self._copy_python_code)
        self.reset_btn = make_button("重置样式", "ghost", lambda: self._apply_preset("classic"))
        for btn in (self.generate_btn, self.save_btn, self.copy_code_btn, self.reset_btn):
            btn.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        action_grid.addWidget(self.generate_btn, 0, 0)
        action_grid.addWidget(self.save_btn, 0, 1)
        action_grid.addWidget(self.copy_code_btn, 1, 0)
        action_grid.addWidget(self.reset_btn, 1, 1)
        action_grid.setColumnStretch(0, 1)
        action_grid.setColumnStretch(1, 1)
        right_body.addLayout(action_grid)

        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        right_body.addWidget(self.error_label)

        # 预览 + 结果
        self.preview_card = Card("生成预览")
        self.preview = ImagePreview(self, min_height=190)
        self.preview.setMinimumWidth(220)
        self.preview_card.body.addWidget(self.preview)
        self.preview_card.setMinimumWidth(240)
        self.preview_card.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        right_body.addWidget(self.preview_card, 1)

        self.result_card = Card("生成结果")
        self.result_card.setMinimumWidth(240)
        self.result = ResultPanel(self, height=100, placeholder="生成后在此显示码类型、尺寸与参数摘要",
                                  copy_text="复制生成信息")
        self.result_card.body.addWidget(self.result)
        right_body.addWidget(self.result_card)
        self.right_scroll = self._panel_scroll(right_content)

        self.splitter.addWidget(self.left_scroll)
        self.splitter.addWidget(self.right_scroll)
        self.splitter.setStretchFactor(0, 3)
        self.splitter.setStretchFactor(1, 2)
        self.splitter.setSizes([640, 430])
        self._layout_vertical = None
        self._apply_responsive_layout(self.width())

        # 信号连接
        self.kind_combo.currentIndexChanged.connect(self._on_kind_changed)
        self.content_edit.textChanged.connect(self._schedule_preview)

    # ------------------------------------------------------------------ 响应式
    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        if hasattr(self, "splitter"):
            self._apply_responsive_layout(event.size().width())

    def _apply_responsive_layout(self, width: int) -> None:
        vertical = width < 760
        if self._layout_vertical == vertical:
            return
        self._layout_vertical = vertical
        self.splitter.setOrientation(
            Qt.Orientation.Vertical if vertical else Qt.Orientation.Horizontal
        )
        if vertical:
            total = max(1, self.height())
            self.splitter.setSizes([max(180, int(total * 0.55)), max(160, int(total * 0.45))])
        else:
            total = max(1, width)
            self.splitter.setSizes([max(360, int(total * 0.6)), max(300, total - int(total * 0.6))])

    def _build_qr_preset_row(self) -> QHBoxLayout:
        row = QHBoxLayout()
        row.setSpacing(8)
        row.addWidget(make_label("预设模板", "muted"))
        self.qr_preset = self._combo(QR_PRESETS, "classic")
        self.qr_preset.setMinimumWidth(140)
        self.qr_preset.currentIndexChanged.connect(self._on_preset_selected)
        row.addWidget(self.qr_preset, 2)
        self.qr_preset_hint = make_label("选择预设可快速套用配色与码点形状，再按需微调。", "hint")
        self.qr_preset_hint.setWordWrap(True)
        row.addWidget(self.qr_preset_hint, 3)
        return row

    def _build_qr_shape_grid(self) -> QGridLayout:
        grid = self._grid()
        self.qr_module = self._combo(MODULE_SHAPES, "square")
        self.qr_frame = self._combo(EYE_SHAPES, "square")
        self.qr_ball = self._combo(EYE_SHAPES, "square")
        self._cell(grid, 0, "码点形状", self.qr_module, "码眼外框", self.qr_frame)
        self._cell(grid, 1, "码眼内点", self.qr_ball)
        for combo in (self.qr_module, self.qr_frame, self.qr_ball):
            combo.currentIndexChanged.connect(self._on_style_edited)
        return grid

    def _build_qr_color_grid(self) -> QGridLayout:
        grid = self._grid()
        # 码点颜色：纯色 / 线性渐变
        self.dot_color = ColorButton((0, 0, 0, 255), self._on_style_edited)
        self.dot_mode = self._combo([("纯色", "solid"), ("线性渐变", "gradient")], "solid")
        self.dot_color2 = ColorButton((46, 107, 230, 255), self._on_style_edited)
        self.dot_angle = self._spin(0, 360, 90, "°", 72)
        dot_box = QHBoxLayout()
        dot_box.setSpacing(6)
        dot_box.addWidget(self.dot_color)
        dot_box.addWidget(self.dot_mode)
        dot_box.addWidget(make_label("止", "hint"))
        dot_box.addWidget(self.dot_color2)
        dot_box.addWidget(self.dot_angle)
        grid.addWidget(make_label("码点填充", "muted"), 0, 0)
        grid.addLayout(dot_box, 0, 1, 1, 3)
        self.dot_color.setToolTip("码点渐变的起始颜色")
        self.dot_color2.setToolTip("码点渐变的结束颜色")

        # 自定义码眼颜色
        self.custom_eye = QCheckBox("自定义码眼颜色")
        self.eye_frame_color = ColorButton((0, 0, 0, 255), self._on_style_edited)
        self.eye_ball_color = ColorButton((0, 0, 0, 255), self._on_style_edited)
        eye_row = QHBoxLayout()
        eye_row.setSpacing(8)
        eye_row.addWidget(self.custom_eye)
        eye_row.addWidget(make_label("外框", "hint"))
        eye_row.addWidget(self.eye_frame_color)
        eye_row.addWidget(make_label("内点", "hint"))
        eye_row.addWidget(self.eye_ball_color)
        eye_row.addStretch(1)
        grid.addLayout(eye_row, 1, 0, 1, 4)

        # 背景与边距
        self.bg_color = ColorButton((255, 255, 255, 255), self._on_style_edited)
        self.qr_quiet = self._spin(0, 16, 4, " 模块", 84)
        self.qr_pixel = self._spin(120, 4096, 600, " px", 96)
        self._cell(grid, 2, "背景颜色", self.bg_color, "导出边长", self.qr_pixel)
        self._cell(grid, 3, "静区边距", self.qr_quiet)
        for combo in (self.dot_mode,):
            combo.currentIndexChanged.connect(self._on_style_edited)
        self.dot_angle.valueChanged.connect(self._on_style_edited)
        self.custom_eye.toggled.connect(self._on_style_edited)
        self.qr_quiet.valueChanged.connect(self._on_style_edited)
        self.qr_pixel.valueChanged.connect(self._on_style_edited)
        self._sync_eye_enabled()
        return grid

    def _build_qr_logo_rows(self) -> QVBoxLayout:
        layer = QVBoxLayout()
        layer.setSpacing(8)
        logo_row = QHBoxLayout()
        logo_row.setSpacing(8)
        logo_row.addWidget(make_label("Logo 图片", "muted"))
        self.logo_edit = QLineEdit()
        self.logo_edit.setPlaceholderText("可选：选择 PNG / JPG / WebP 图片作为中心 Logo")
        self.logo_edit.setMinimumWidth(120)
        self.logo_edit.setClearButtonEnabled(True)
        self.logo_edit.textChanged.connect(self._on_style_edited)
        self.logo_browse_btn = make_button("选择", "ghost", self._pick_logo)
        self.logo_clear_btn = make_button("清除", "ghost", lambda: self.logo_edit.clear())
        logo_row.addWidget(self.logo_edit, 1)
        logo_row.addWidget(self.logo_browse_btn)
        logo_row.addWidget(self.logo_clear_btn)
        layer.addLayout(logo_row)

        grid = self._grid()
        self.logo_shape = self._combo([("保持原图", "original"), ("圆角", "rounded"), ("圆形", "circle")], "rounded")
        self.logo_scale = self._spin(8, 32, 22, "%", 76)
        self.logo_padding = self._spin(0, 20, 6, "%", 76)
        self.logo_bg = ColorButton((255, 255, 255, 255), self._on_style_edited)
        self._cell(grid, 0, "Logo 形状", self.logo_shape, "Logo 占比", self.logo_scale)
        self._cell(grid, 1, "Logo 留白", self.logo_padding, "Logo 底色", self.logo_bg)
        layer.addLayout(grid)
        self.logo_shape.currentIndexChanged.connect(self._on_style_edited)
        self.logo_scale.valueChanged.connect(self._on_style_edited)
        self.logo_padding.valueChanged.connect(self._on_style_edited)
        return layer

    def _build_qr_encode_grid(self) -> QGridLayout:
        grid = self._grid()
        self.qr_ec = self._combo([("M（约 15%）", "M"), ("L（约 7%）", "L"),
                                  ("Q（约 25%）", "Q"), ("H（约 30%）", "H")], "M")
        self.qr_version = self._spin(0, 40, 0, "", 76)
        self.qr_version.setToolTip("0 表示按内容自动选择最小版本")
        self.qr_mask = self._combo([("自动", -1)] + [(f"掩码 {i}", i) for i in range(8)], -1)
        self.qr_boost = QCheckBox("自动提升容错")
        self._cell(grid, 0, "容错等级", self.qr_ec, "版本（0 自动）", self.qr_version)
        mask_row = QHBoxLayout()
        mask_row.setSpacing(8)
        mask_row.addWidget(make_label("掩码", "muted"))
        mask_row.addWidget(self.qr_mask, 1)
        mask_row.addWidget(self.qr_boost)
        grid.addLayout(mask_row, 1, 0, 1, 4)
        self.qr_ec.currentIndexChanged.connect(self._on_style_edited)
        self.qr_version.valueChanged.connect(self._on_style_edited)
        self.qr_mask.currentIndexChanged.connect(self._on_style_edited)
        self.qr_boost.toggled.connect(self._on_style_edited)
        return grid

    def _build_other_grid(self) -> QGridLayout:
        grid = self._grid()
        # 一维码
        self.linear_width = self._spin(1, 12, 3, " px", 72)
        self.linear_height = self._spin(24, 400, 100, " px", 82)
        self.linear_quiet = self._spin(0, 60, 10, " 模块", 82)
        self.linear_pixel = self._spin(0, 4096, 0, " px", 88)
        self.linear_widgets = [
            make_label("模块宽度", "muted"), self.linear_width,
            make_label("条码高度", "muted"), self.linear_height,
            make_label("静区边距", "muted"), self.linear_quiet,
            make_label("最大边长（0 原图）", "muted"), self.linear_pixel,
        ]
        self._cell(grid, 0, "模块宽度", self.linear_width, "条码高度", self.linear_height)
        self._cell(grid, 1, "静区边距", self.linear_quiet, "最大边长（0 原图）", self.linear_pixel)

        # 矩阵码
        self.matrix_pixel = self._spin(64, 4096, 480, " px", 92)
        self.matrix_quiet = self._spin(0, 32, 4, " 模块", 84)
        self.pdf_columns = self._spin(1, 30, 6, "", 76)
        self.pdf_security = self._spin(0, 8, 2, "", 76)
        self.aztec_compact = QCheckBox("Compact 紧凑模式")
        self.aztec_ec = self._spin(5, 95, 23, "%", 76)
        self.matrix_widgets = [
            make_label("像素边长", "muted"), self.matrix_pixel,
            make_label("静区边距", "muted"), self.matrix_quiet,
        ]
        self._cell(grid, 2, "像素边长", self.matrix_pixel, "静区边距", self.matrix_quiet)
        self.pdf_widgets = [
            make_label("PDF417 列数", "muted"), self.pdf_columns,
            make_label("纠错级别（0-8）", "muted"), self.pdf_security,
        ]
        self._cell(grid, 4, "PDF417 列数", self.pdf_columns, "纠错级别（0-8）", self.pdf_security)
        self.aztec_widgets = [
            make_label("Aztec 纠错比例", "muted"), self.aztec_ec, self.aztec_compact,
        ]
        self._cell(grid, 6, "Aztec 纠错比例", self.aztec_ec)
        grid.addWidget(self.aztec_compact, 7, 0, 1, 4)

        # MaxiCode
        self.maxi_mode = self._combo([("4 · 标准", 4), ("2 · 邮编数字", 2),
                                      ("3 · 邮编字母数字", 3), ("5 · 增强", 5)], 4)
        self.maxi_postal = QLineEdit("123456789")
        self.maxi_postal.setPlaceholderText("邮编（模式 2/3）")
        self.maxi_postal.setMinimumWidth(110)
        self.maxi_country = self._spin(0, 999, 840, "", 68)
        self.maxi_service = self._spin(0, 999, 0, "", 68)
        self.maxi_scale = self._spin(2, 16, 8, " px", 72)
        self.maxi_quiet = self._spin(0, 16, 2, " 模块", 80)
        row = 8
        self._cell(grid, row, "MaxiCode 模式", self.maxi_mode, "邮编", self.maxi_postal)
        self._cell(grid, row + 1, "国家码", self.maxi_country, "服务类别", self.maxi_service)
        self._cell(grid, row + 2, "六边形尺寸", self.maxi_scale, "静区边距", self.maxi_quiet)

        # 水印码
        self.watermark_hint = make_label("水印码使用“编码内容”作为载荷，生成盲水印载体图；像素边长复用矩阵码设置（默认 480）。", "hint")
        self.watermark_hint.setWordWrap(True)
        grid.addWidget(self.watermark_hint, row + 3, 0, 1, 4)
        self._linear_rows = (0, 1)
        self._matrix_rows = (2, 3)
        self._pdf_rows = (4, 5)
        self._aztec_rows = (6, 7)
        self._maxi_rows = (8, 9, 10)

        # 参数变化时刷新预览
        self.linear_width.valueChanged.connect(self._schedule_preview)
        self.linear_height.valueChanged.connect(self._schedule_preview)
        self.linear_quiet.valueChanged.connect(self._schedule_preview)
        self.linear_pixel.valueChanged.connect(self._schedule_preview)
        self.matrix_pixel.valueChanged.connect(self._schedule_preview)
        self.matrix_quiet.valueChanged.connect(self._schedule_preview)
        self.pdf_columns.valueChanged.connect(self._schedule_preview)
        self.pdf_security.valueChanged.connect(self._schedule_preview)
        self.aztec_compact.toggled.connect(self._schedule_preview)
        self.aztec_ec.valueChanged.connect(self._schedule_preview)
        self.maxi_mode.currentIndexChanged.connect(self._schedule_preview)
        self.maxi_postal.textChanged.connect(self._schedule_preview)
        self.maxi_country.valueChanged.connect(self._schedule_preview)
        self.maxi_service.valueChanged.connect(self._schedule_preview)
        self.maxi_scale.valueChanged.connect(self._schedule_preview)
        self.maxi_quiet.valueChanged.connect(self._schedule_preview)
        return grid

    # ------------------------------------------------------------------ 交互与状态
    def _kind(self) -> str:
        return str(self.kind_combo.currentData() or "qrcode")

    def _set_visible(self, widgets: Sequence[QWidget], visible: bool) -> None:
        for widget in widgets:
            if widget is not None:
                widget.setVisible(bool(visible))

    def _set_grid_row_visible(self, grid: QGridLayout, row: int, visible: bool) -> None:
        for col in range(grid.columnCount()):
            item = grid.itemAtPosition(row, col)
            if item is not None and item.widget() is not None:
                item.widget().setVisible(bool(visible))

    def _on_kind_changed(self, *_args: Any) -> None:
        kind = self._kind()
        is_qr = kind == "qrcode"
        self.qr_card.setVisible(is_qr)
        self.other_card.setVisible(not is_qr)
        self._set_grid_row_visible(self._other_grid, 0, False)
        self._set_grid_row_visible(self._other_grid, 1, False)
        self._set_grid_row_visible(self._other_grid, 2, False)
        self._set_grid_row_visible(self._other_grid, 3, False)
        self._set_grid_row_visible(self._other_grid, 4, False)
        self._set_grid_row_visible(self._other_grid, 5, False)
        self._set_grid_row_visible(self._other_grid, 6, False)
        self._set_grid_row_visible(self._other_grid, 7, False)
        for row in self._maxi_rows:
            self._set_grid_row_visible(self._other_grid, row, False)
        self._set_grid_row_visible(self._other_grid, 11, False)

        hints = {
            "qrcode": "二维码支持码点/码眼形状、纯色或线性渐变、背景、Logo、边距、容错、版本与掩码等样式。",
            "ean13": "EAN-13：12 位数字自动补校验位，或输入 13 位完整码。",
            "upca": "UPC-A：11 位数字自动补校验位，或输入 12 位完整码。",
            "code128": "Code 128：支持 ASCII 文本与数字（Start B 编码）。",
            "code39": "Code 39：支持数字、大写字母与 - . 空格 $ / + %。",
            "itf": "ITF：支持偶数位数字；13 位自动补 ITF-14 校验位，14 位需校验正确。",
            "codabar": "Codabar：支持数字与 - $ : / . +，可自动补 A/B 起止符。",
            "datamatrix": "Data Matrix（ECC200）：支持 ASCII、数字对与 UTF-8 中文。",
            "pdf417": "PDF417：可配置列数与纠错级别，适用于较长文本。",
            "aztec": "Aztec：支持紧凑模式与纠错比例配置。",
            "maxicode": "MaxiCode：模式 2/3 使用邮编、国家码与服务类别，模式 4/5 直接编码文本。",
            "watermark": "水印码：生成可嵌水印的载体图，用于盲水印测试。",
        }
        self.kind_hint.setText(hints.get(kind, ""))

        if kind in LINEAR_KINDS:
            for row in self._linear_rows:
                self._set_grid_row_visible(self._other_grid, row, True)
        elif kind in MATRIX_KINDS:
            self._set_grid_row_visible(self._other_grid, 2, True)
            self._set_grid_row_visible(self._other_grid, 3, True)
            if kind == "pdf417":
                self._set_grid_row_visible(self._other_grid, 4, True)
                self._set_grid_row_visible(self._other_grid, 5, True)
            if kind == "aztec":
                self._set_grid_row_visible(self._other_grid, 6, True)
                self._set_grid_row_visible(self._other_grid, 7, True)
        elif kind == "maxicode":
            for row in self._maxi_rows:
                self._set_grid_row_visible(self._other_grid, row, True)
        elif kind == "watermark":
            self._set_grid_row_visible(self._other_grid, 2, True)
            self._set_grid_row_visible(self._other_grid, 11, True)
        self._schedule_preview()

    def _set_combo_data(self, combo: QComboBox, data: Any) -> None:
        idx = combo.findData(data)
        if idx >= 0:
            combo.setCurrentIndex(idx)

    def _apply_preset(self, key: str) -> None:
        style = preset_style(key or "classic")
        self._applying = True
        try:
            self._set_combo_data(self.qr_preset, key)
            self._set_combo_data(self.qr_module, style.module_shape)
            self._set_combo_data(self.qr_frame, style.eye_frame_shape)
            self._set_combo_data(self.qr_ball, style.eye_ball_shape)
            self.dot_mode.setCurrentIndex(max(0, self.dot_mode.findData(style.dot_fill.mode)))
            self.dot_color.set_color(style.dot_fill.color1)
            self.dot_color2.set_color(style.dot_fill.color2)
            self.dot_angle.setValue(int(round(style.dot_fill.angle)))
            self.custom_eye.setChecked(bool(style.custom_eye_colors))
            self.eye_frame_color.set_color(style.eye_frame_fill.color1)
            self.eye_ball_color.set_color(style.eye_ball_fill.color1)
            self.bg_color.set_color(style.background_fill.color1)
            self._set_combo_data(self.logo_shape, style.logo_shape)
            self.logo_scale.setValue(int(round(style.logo_scale * 100)))
            self.logo_padding.setValue(int(round(style.logo_padding * 100)))
            self.logo_bg.set_color(style.logo_background)
        finally:
            self._applying = False
        self._sync_eye_enabled()
        self._schedule_preview()

    def _on_preset_selected(self, *_args: Any) -> None:
        if self._applying:
            return
        key = str(self.qr_preset.currentData() or "")
        if key:
            self._apply_preset(key)

    def _on_style_edited(self, *_args: Any) -> None:
        if self._applying:
            return
        idx = self.qr_preset.findData("")
        if idx >= 0 and self.qr_preset.currentIndex() != idx:
            self._applying = True
            self.qr_preset.setCurrentIndex(idx)
            self._applying = False
        self._sync_eye_enabled()
        self._schedule_preview()

    def _sync_eye_enabled(self) -> None:
        enabled = self.custom_eye.isChecked()
        self.eye_frame_color.setEnabled(enabled)
        self.eye_ball_color.setEnabled(enabled)
        mode = str(self.dot_mode.currentData() or "solid")
        self.dot_color2.setEnabled(mode == "gradient")
        self.dot_angle.setEnabled(mode == "gradient")

    def _pick_logo(self) -> None:
        path, _ = QFileDialog.getOpenFileName(
            self, "选择 Logo 图片", self.logo_edit.text().strip(),
            "图片文件 (*.png *.jpg *.jpeg *.webp *.bmp *.tif *.tiff *.gif);;所有文件 (*)",
        )
        if path:
            self.logo_edit.setText(path)

    def _schedule_preview(self, *_args: Any) -> None:
        if self._applying:
            return
        self._preview_timer.start()

    # ------------------------------------------------------------------ 参数收集
    def _fill_from_ui(self, mode: str, c1: Tuple[int, int, int, int],
                      c2: Tuple[int, int, int, int], angle: int) -> ColorFill:
        if mode == "gradient":
            return gradient(c1, c2, float(angle))
        return solid(c1)

    def _qr_style(self) -> QRCodeStyle:
        dot_mode = str(self.dot_mode.currentData() or "solid")
        dot_fill = self._fill_from_ui(dot_mode, self.dot_color.color(),
                                      self.dot_color2.color(), self.dot_angle.value())
        custom_eye = self.custom_eye.isChecked()
        frame_color = self.eye_frame_color.color() if custom_eye else self.dot_color.color()
        ball_color = self.eye_ball_color.color() if custom_eye else self.dot_color.color()
        return QRCodeStyle(
            module_shape=str(self.qr_module.currentData() or "square"),
            eye_frame_shape=str(self.qr_frame.currentData() or "square"),
            eye_ball_shape=str(self.qr_ball.currentData() or "square"),
            dot_fill=dot_fill,
            custom_eye_colors=custom_eye,
            eye_frame_fill=solid(frame_color),
            eye_ball_fill=solid(ball_color),
            background_fill=solid(self.bg_color.color()),
            logo_shape=str(self.logo_shape.currentData() or "rounded"),
            logo_scale=self.logo_scale.value() / 100.0,
            logo_padding=self.logo_padding.value() / 100.0,
            logo_background=self.logo_bg.color(),
        )

    def _qr_options(self) -> QRGenerateOptions:
        mask = self.qr_mask.currentData()
        return QRGenerateOptions(
            ec_level=str(self.qr_ec.currentData() or "M"),
            version=self.qr_version.value(),
            quiet_zone=self.qr_quiet.value(),
            pixel_size=self.qr_pixel.value(),
            mask_pattern=int(mask if mask is not None else -1),
            boost_error_correction=self.qr_boost.isChecked(),
        )

    def _linear_options(self) -> LinearBarcodeOptions:
        return LinearBarcodeOptions(
            module_width=self.linear_width.value(),
            height=self.linear_height.value(),
            quiet_zone=self.linear_quiet.value(),
            pixel_size=self.linear_pixel.value(),
        )

    def _matrix_options(self) -> MatrixBarcodeOptions:
        return MatrixBarcodeOptions(
            pixel_size=self.matrix_pixel.value(),
            quiet_zone=self.matrix_quiet.value(),
            columns=self.pdf_columns.value(),
            security_level=self.pdf_security.value(),
            compact=self.aztec_compact.isChecked(),
            ec_percent=self.aztec_ec.value(),
            maxicode_mode=int(self.maxi_mode.currentData() or 4),
            maxicode_scale=self.maxi_scale.value(),
            maxicode_quiet_zone=self.maxi_quiet.value(),
            postal_code=self.maxi_postal.text().strip(),
            country_code=self.maxi_country.value(),
            service_class=self.maxi_service.value(),
        )

    def _generate_image(self) -> Any:
        kind = self._kind()
        text = self.content_edit.toPlainText().strip()
        if not text:
            raise ValueError("请先输入编码内容。")
        logo_path = self.logo_edit.text().strip() if kind == "qrcode" else ""
        if logo_path and not Path(logo_path).expanduser().is_file():
            raise ValueError(f"Logo 图片不存在：{logo_path}")
        if kind == "watermark":
            return generate_code_image("watermark", text, matrix_opts=self._matrix_options())
        return generate_code_image(
            kind, text,
            linear_opts=self._linear_options() if kind in LINEAR_KINDS else None,
            matrix_opts=self._matrix_options() if kind not in ("qrcode",) else None,
            qr_opts=self._qr_options() if kind == "qrcode" else None,
            qr_style=self._qr_style() if kind == "qrcode" else None,
            qr_logo=logo_path or None,
        )

    # ------------------------------------------------------------------ 生成 / 保存 / 导出
    def generate_preview(self) -> None:
        self._preview_timer.stop()
        kind = self._kind()
        text = self.content_edit.toPlainText().strip()
        if not text:
            self._last_image = None
            self._last_error = "请先输入编码内容。"
            show_error(self.error_label, self._last_error)
            self.preview.clear("输入内容后自动生成预览")
            self.result.set_status("idle", "等待输入")
            self.result.set_result("")
            self.result.set_details([])
            self.result.set_hint("")
            self.save_btn.setEnabled(False)
            return
        try:
            started = time.time()
            image = self._generate_image()
            cost_ms = (time.time() - started) * 1000.0
        except Exception as exc:  # noqa: BLE001
            self._last_image = None
            self._last_error = str(exc)
            show_error(self.error_label, self._last_error)
            self.preview.clear("生成失败，请检查参数")
            self.result.set_status("error", "生成失败")
            self.result.set_result(str(exc))
            self.result.set_details([])
            self.result.set_hint("")
            self.save_btn.setEnabled(False)
            return

        self._last_error = ""
        show_error(self.error_label, "")
        self._last_image = image
        self.preview.set_image(image)
        self.save_btn.setEnabled(True)

        details: list[tuple[str, str]] = [
            ("码类型", self._kind_label(kind)),
            ("图像尺寸", f"{image.width} × {image.height} px"),
            ("编码内容", text if len(text) <= 60 else text[:57] + "…"),
        ]
        if kind == "qrcode":
            try:
                info = encode_qr(text, self._qr_options())
                details.extend([
                    ("QR 版本", f"v{info.get('version')}"),
                    ("纠错等级", str(info.get("ec_level"))),
                    ("掩码", str(info.get("mask"))),
                    ("静区边距", f"{self.qr_quiet.value()} 模块"),
                    ("Logo", Path(self.logo_edit.text().strip()).name if self.logo_edit.text().strip() else "无"),
                ])
            except Exception:  # noqa: BLE001
                pass
        elif kind in LINEAR_KINDS:
            details.append(("模块宽度", f"{self.linear_width.value()} px"))
            details.append(("静区边距", f"{self.linear_quiet.value()} 模块"))
        elif kind == "pdf417":
            details.extend([("列数", str(self.pdf_columns.value())), ("纠错级别", str(self.pdf_security.value()))])
        elif kind == "aztec":
            details.extend([("Compact", "是" if self.aztec_compact.isChecked() else "否"),
                            ("纠错比例", f"{self.aztec_ec.value()}%")])
        elif kind == "maxicode":
            details.extend([("模式", str(self.maxi_mode.currentData())),
                            ("六边形尺寸", f"{self.maxi_scale.value()} px")])
            if int(self.maxi_mode.currentData() or 4) in (2, 3):
                details.extend([("邮编", self.maxi_postal.text().strip() or "（空）"),
                                ("国家码", str(self.maxi_country.value())),
                                ("服务类别", str(self.maxi_service.value()))])
        elif kind == "watermark":
            details.append(("载体尺寸", f"{image.width} × {image.height} px"))

        self._last_info = {"kind": kind, "text": text, "image": image, "details": details}
        summary = "\n".join(f"{k}：{v}" for k, v in details)
        self.result.set_status("success", "生成成功")
        self.result.set_note(f"{cost_ms:.0f} ms")
        self.result.set_result(summary)
        self.result.set_details([])
        self.result.set_hint("预览图可点击查看大图；点击“保存 PNG”导出到本地。")

    @staticmethod
    def _kind_label(kind: str) -> str:
        for key, label in CODE_KINDS:
            if key == kind:
                return label
        return kind

    def _save_image(self) -> None:
        if self._last_image is None or self._last_error:
            self.generate_preview()
        if self._last_image is None:
            self.toast("没有可保存的图片", "warning")
            return
        kind = self._kind()
        stamp = time.strftime("%Y%m%d_%H%M%S")
        default_name = str(Path.home() / f"{kind}_{stamp}.png")
        path, _ = QFileDialog.getSaveFileName(
            self, "保存生成的码图", default_name,
            "PNG 图片 (*.png);;JPEG 图片 (*.jpg *.jpeg);;所有文件 (*)",
        )
        if not path:
            return
        try:
            saved = save_image_smart(self._last_image, path)
        except Exception as exc:  # noqa: BLE001
            show_error(self.error_label, f"保存失败：{exc}")
            self.toast("保存失败", "error")
            return
        show_error(self.error_label, "")
        self.result.set_hint(f"已保存到：{saved}")
        self.toast("已保存图片", "success")
        self.log(f"码生成：已保存 {saved}")

    def _python_code(self) -> str:
        kind = self._kind()
        text = self.content_edit.toPlainText().strip()
        if kind == "qrcode":
            return (
                "from qcore_watermark.qrcode_gen import QRGenerateOptions, render_qr_image\n"
                "from qcore_watermark.barcode_gen import generate_code_image\n\n"
                f"text = {text!r}\n"
                f"opts = {self._qr_options()!r}\n"
                f"style = {self._qr_style()!r}\n"
                f"logo = {self.logo_edit.text().strip()!r} or None\n"
                "image = render_qr_image(text, opts, style, logo)\n"
                'image.save("qrcode.png")\n'
            )
        lines = [
            "from qcore_watermark.barcode_gen import (",
            "    generate_code_image, LinearBarcodeOptions, MatrixBarcodeOptions,",
            ")",
            "",
            f"text = {text!r}",
            f"image = generate_code_image(",
            f"    {kind!r}, text,",
            f"    linear_opts={self._linear_options()!r},",
            f"    matrix_opts={self._matrix_options()!r},",
            ")",
            'image.save("barcode.png")',
        ]
        return "\n".join(lines) + "\n"

    def _copy_python_code(self) -> None:
        copy_to_clipboard(self, self._python_code())
        self.toast("已复制 Python 代码", "success")