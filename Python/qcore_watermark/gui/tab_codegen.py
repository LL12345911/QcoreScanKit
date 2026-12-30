"""码生成页签：二维码花式样式编辑器，以及一维码 / 二维矩阵码 / 水印码生成。"""

from __future__ import annotations

import time
from pathlib import Path
from typing import Any, Optional, Sequence, Tuple

from PIL import Image, ImageChops, ImageDraw

from PySide6.QtCore import QSignalBlocker, QSize, Qt, QTimer
from PySide6.QtGui import QColor, QIcon, QImage, QPalette, QPixmap
from PySide6.QtWidgets import (
    QApplication, QCheckBox, QColorDialog, QComboBox, QFileDialog, QFrame, QGridLayout, QHBoxLayout,
    QLabel, QLineEdit, QPushButton, QScrollArea, QSizePolicy, QSpinBox, QSplitter,
    QStyledItemDelegate, QVBoxLayout, QWidget,
)

from ..barcode_gen import (
    CODE_KINDS, LinearBarcodeOptions, MatrixBarcodeOptions, generate_code_image,
)
from ..qrcode_gen import (
    COLOR_PALETTE, EYE_SHAPE_CHOICES, EYE_SHAPE_OPTIONS, EYE_STYLE_FRAME_BALL, EYE_STYLE_PRESETS,
    FOREGROUND_PATTERNS, MODULE_SHAPES, ColorFill, QRCodeStyle, QRGenerateOptions,
    _draw_eye_masks, _draw_module_shapes, _pattern_field, encode_qr, foreground,
    gradient, preset_style, radial_gradient, solid,
)
from .common import (
    BaseTab, Card, ImagePreview, ResultPanel, copy_to_clipboard, is_image_path,
    make_button, make_label, make_text_edit, parse_drop_paths, save_image_smart,
    set_active, show_error,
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

EYE_SHAPES = EYE_SHAPE_OPTIONS

LINEAR_KINDS = {"ean13", "upca", "code128", "code39", "itf", "codabar"}
MATRIX_KINDS = {"datamatrix", "pdf417", "aztec"}


def _rgba(color: Any) -> Tuple[int, int, int, int]:
    """将 #RRGGBB / #RRGGBBAA 字符串或 RGB/RGBA 序列统一转为 RGBA 元组。"""
    if isinstance(color, str):
        value = color.strip().lstrip("#")
        try:
            if len(value) == 6:
                return int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), 255
            if len(value) == 8:
                return (int(value[0:2], 16), int(value[2:4], 16),
                        int(value[4:6], 16), int(value[6:8], 16))
        except ValueError:
            return 0, 0, 0, 255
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


class ImageDropLineEdit(QLineEdit):
    """支持拖入图片文件的路径输入框。"""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setAcceptDrops(True)
        self._drag_paths: list[str] = []

    def _image_paths_from_mime(self, mime: Any) -> list[str]:
        paths: list[str] = []
        if mime is None:
            return paths
        if mime.hasUrls():
            paths.extend(url.toLocalFile() for url in mime.urls() if url.isLocalFile())
        elif mime.hasText():
            paths.extend(parse_drop_paths(self, mime.text()))
        return [str(Path(p).expanduser()) for p in paths
                if p and Path(p).expanduser().is_file() and is_image_path(p)]

    def _set_drag_active(self, active: bool) -> None:
        if bool(self.property("dragActive")) == active:
            return
        self.setProperty("dragActive", active)
        style = self.style()
        if style is not None:
            style.unpolish(self)
            style.polish(self)
        self.update()

    def dragEnterEvent(self, event) -> None:  # noqa: N802
        self._drag_paths = self._image_paths_from_mime(event.mimeData())
        if self._drag_paths:
            self._set_drag_active(True)
            event.acceptProposedAction()
        else:
            super().dragEnterEvent(event)

    def dragMoveEvent(self, event) -> None:  # noqa: N802
        self._drag_paths = self._image_paths_from_mime(event.mimeData())
        if self._drag_paths:
            event.acceptProposedAction()
        else:
            super().dragMoveEvent(event)

    def dragLeaveEvent(self, event) -> None:  # noqa: N802
        self._set_drag_active(False)
        self._drag_paths = []
        super().dragLeaveEvent(event)

    def dropEvent(self, event) -> None:  # noqa: N802
        paths = self._image_paths_from_mime(event.mimeData())
        self._set_drag_active(False)
        self._drag_paths = []
        if paths:
            self.setText(paths[0])
            event.acceptProposedAction()
        else:
            super().dropEvent(event)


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


def _pil_to_pixmap(img: Image.Image, size: int = 28) -> QPixmap:
    """将 PIL 图片转为指定尺寸的透明 QPixmap。"""
    img = img.convert("RGBA")
    data = img.tobytes("raw", "RGBA")
    qimg = QImage(data, img.width, img.height, img.width * 4, QImage.Format.Format_RGBA8888).copy()
    return QPixmap.fromImage(qimg).scaled(
        size, size, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation
    )


def _pil_to_qicon(img: Image.Image, size: int = 28) -> QIcon:
    """将 PIL 图片转为 Qt 图标（保持透明通道）。"""
    return QIcon(_pil_to_pixmap(img, size))


def _shape_icon_color() -> Tuple[int, int, int, int]:
    """根据当前主题返回码点/码眼示意图形颜色，保证浅色与深色背景都清晰可见。"""
    app = QApplication.instance()
    if app is not None:
        base = app.palette().color(QPalette.ColorRole.Base)
        if base.lightness() < 128:
            return (201, 212, 226, 255)
    return (63, 79, 99, 255)


def _mask_rgba(mask: Image.Image, color: Tuple[int, int, int, int]) -> Image.Image:
    rgba = Image.new("RGBA", mask.size, (color[0], color[1], color[2], 0))
    if len(color) > 3 and color[3] != 255:
        alpha = mask.point(lambda v: int(v * color[3] / 255))
    else:
        alpha = mask
    rgba.putalpha(alpha)
    return rgba


def _shape_qicon(mask: Image.Image, size: int, color: Tuple[int, int, int, int]) -> QIcon:
    """生成在普通行与选中行都清晰可见的码点/码眼形状图标。

    浅色主题选中背景为淡蓝、深色主题为深蓝，均与码点图标配色有足够对比，
    因此 Selected 位图沿用同一前景色，避免白色图标落在浅色选中行上看不清。
    """
    icon = QIcon()
    normal_rgba = _mask_rgba(mask, color)
    selected_rgba = normal_rgba
    # 同时提供 1x/2x 位图，避免 Retina 屏上 6×6 微型码阵被放大后发虚。
    for dpr in (1, 2):
        for pix, mode in (
            (_pil_to_pixmap(normal_rgba, size * dpr), QIcon.Mode.Normal),
            (_pil_to_pixmap(selected_rgba, size * dpr), QIcon.Mode.Selected),
        ):
            pix.setDevicePixelRatio(float(dpr))
            icon.addPixmap(pix, mode)
    return icon


# 码点形状选择器图标使用的 6×6 示例码阵，与 iOS QCQRDrawModuleGlyph 对齐。
# 20px 显示尺寸下每个模块约 3.3px，与参考图模块尺寸接近（参考图为 10×10
# 但显示约 36px），既能看出码阵结构，又能清楚分辨圆点/星形/条纹/网格等形状。
_MODULE_ICON_SAMPLE = (
    "#.#..#",
    ".###.#",
    "##.###",
    "#.###.",
    "###.#.",
    "#..#.#",
)
_MODULE_ICON_SIZE = 16
_MODULE_ICON_ROW_HEIGHT = 20
_MODULE_ICON_CELL = 12
_MODULE_ICON_DIM = 21
_MODULE_ICON_OFFSET = 7


class _CompactComboItemDelegate(QStyledItemDelegate):
    """固定下拉列表项高度，让带小图标的形状列表更紧凑。"""

    def __init__(self, row_height: int, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._row_height = row_height

    def sizeHint(self, option: Any, index: Any) -> QSize:
        size = super().sizeHint(option, index)
        return QSize(size.width(), self._row_height)


def _module_shape_icon(shape: str, size: int = 28,
                       color: Tuple[int, int, int, int] = (63, 79, 99, 255)) -> QIcon:
    """按参考图绘制 6×6 微型二维码预览图标。

    示例码阵放在 dim=21 矩阵的右下非码眼区域（行列 7..12），再复用真实码点
    几何渲染并裁切缩放，保证选择器图标与实际生成效果一致。
    """
    cell = _MODULE_ICON_CELL
    dim = _MODULE_ICON_DIM
    off = _MODULE_ICON_OFFSET
    mask = Image.new("L", (dim * cell, dim * cell), 0)
    matrix = [[0] * dim for _ in range(dim)]
    for r, row in enumerate(_MODULE_ICON_SAMPLE):
        for c, ch in enumerate(row):
            matrix[off + r][off + c] = 1 if ch == "#" else 0
    _draw_module_shapes(mask, matrix, dim, 0, cell, shape)
    side = len(_MODULE_ICON_SAMPLE) * cell
    mask = mask.crop((off * cell, off * cell, off * cell + side, off * cell + side))
    return _shape_qicon(mask, size, color)


def _eye_shape_icon(frame_shape: str, ball_shape: str, size: int = 28,
                    color: Tuple[int, int, int, int] = (63, 79, 99, 255)) -> QIcon:
    cell = 7
    side = cell * 7
    frame = Image.new("L", (side, side), 0)
    ball = Image.new("L", (side, side), 0)
    if frame_shape == "four_eye":
        # 四码眼图标：加粗外框 + 居中细小方点，与选择器参考图一致。
        fdraw = ImageDraw.Draw(frame)
        bdraw = ImageDraw.Draw(ball)
        fdraw.rectangle((0, 0, side - 1, side - 1), fill=255)
        inset = int(round(cell * 1.36))
        fdraw.rectangle((inset, inset, side - 1 - inset, side - 1 - inset), fill=0)
        half = cell * 0.72
        cx = cy = (side - 1) / 2.0
        bdraw.rectangle((cx - half, cy - half, cx + half, cy + half), fill=255)
    else:
        # 气泡图标按参考图将尖角放在右下角；眼睛与单圆角使用左上基准朝向。
        mirror_v = "bubble" in (frame_shape, ball_shape)
        _draw_eye_masks(frame, ball, 0, 0, cell, frame_shape, ball_shape, 0,
                        mirror_h=False, mirror_v=mirror_v)
    # 码眼外框与内点可能重叠，必须取并集而不是直接 paste 覆盖外框。
    merged = ImageChops.lighter(frame, ball)
    return _shape_qicon(merged, size, color)


def _pattern_icon(index: int, size: int = 36) -> QIcon:
    arr = _pattern_field(index, 96, 0, 0, 96)
    data = arr.astype("uint8")
    img = Image.fromarray(data, mode="RGBA")
    return _pil_to_qicon(img, size)


class FillEditor(QWidget):
    """纯色 / 渐变色 / 前景图填充编辑器（带色板、最近使用与图案选择）。"""

    _DIRECTIONS = [("垂直", "vertical"), ("水平", "horizontal"),
                   ("对角", "diagonal"), ("中心", "center")]
    _MODE_LABELS = [("纯色", "solid"), ("渐变色", "gradient"), ("前景图", "image")]

    def __init__(self, initial: ColorFill, on_change: Any, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._on_change = on_change
        self._setting = False
        self._center = False
        self._selected_pattern = 0
        self._custom_image: Any = None
        self._image_path = ""
        self._recent_colors: list[Tuple[int, int, int, int]] = []
        self._palette_buttons: list[Tuple[QPushButton, Tuple[int, int, int, int]]] = []

        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(6)

        self._mode_row = QHBoxLayout()
        self._mode_row.setSpacing(6)
        self.mode_combo = QComboBox()
        for label, key in self._MODE_LABELS:
            self.mode_combo.addItem(label, key)
        self.mode_combo.setFixedWidth(82)
        self.color1_btn = ColorButton(initial.color1, self._on_any)
        self._arrow_label = make_label("→", "hint")
        self.color2_btn = ColorButton(initial.color2, self._on_any)
        self.custom_color_btn = make_button("自定义颜色", "ghost", self._pick_custom_color)
        self.custom_color_btn.setFixedHeight(28)
        self._mode_row.addWidget(self.mode_combo)
        self._mode_row.addWidget(self.color1_btn)
        self._mode_row.addWidget(self._arrow_label)
        self._mode_row.addWidget(self.color2_btn)
        self._mode_row.addWidget(self.custom_color_btn)
        self._mode_row.addStretch(1)
        root.addLayout(self._mode_row)

        self._gradient_wrap = QWidget()
        grad_layout = QHBoxLayout(self._gradient_wrap)
        grad_layout.setContentsMargins(0, 0, 0, 0)
        grad_layout.setSpacing(6)
        self.direction_combo = QComboBox()
        for label, key in self._DIRECTIONS:
            self.direction_combo.addItem(label, key)
        self.angle_spin = QSpinBox()
        self.angle_spin.setRange(0, 360)
        self.angle_spin.setSuffix("°")
        self.angle_spin.setFixedWidth(66)
        self._direction_label = make_label("渐变方向", "muted")
        self._angle_label = make_label("角度", "hint")
        grad_layout.addWidget(self._direction_label)
        grad_layout.addWidget(self.direction_combo)
        grad_layout.addWidget(self._angle_label)
        grad_layout.addWidget(self.angle_spin)
        grad_layout.addStretch(1)
        root.addWidget(self._gradient_wrap)

        self._palette_wrap = QWidget()
        palette_layout = QVBoxLayout(self._palette_wrap)
        palette_layout.setContentsMargins(0, 0, 0, 0)
        palette_layout.setSpacing(4)
        palette_head = QHBoxLayout()
        palette_head.setSpacing(6)
        palette_head.addWidget(make_label("色板", "hint"))
        self._palette_target_label = make_label("应用至", "hint")
        palette_head.addWidget(self._palette_target_label)
        self.palette_target = QComboBox()
        self.palette_target.addItem("颜色 1", 1)
        self.palette_target.addItem("颜色 2", 2)
        self.palette_target.setFixedWidth(76)
        palette_head.addWidget(self.palette_target)
        palette_head.addStretch(1)
        palette_layout.addLayout(palette_head)
        swatch_grid = QGridLayout()
        swatch_grid.setHorizontalSpacing(3)
        swatch_grid.setVerticalSpacing(3)
        for i, hex_color in enumerate(COLOR_PALETTE):
            rgba = _rgba(hex_color)
            btn = QPushButton()
            btn.setFixedSize(20, 20)
            btn.setCursor(Qt.CursorShape.PointingHandCursor)
            btn.setToolTip(hex_color.upper())
            btn.setStyleSheet(
                f"QPushButton {{ background: {hex_color}; border: 1px solid rgba(100,110,125,0.4);"
                " border-radius: 4px; padding: 0; }"
                "QPushButton:hover { border: 2px solid #2563EB; }"
            )
            btn.clicked.connect(lambda _checked=False, c=rgba: self._apply_palette_color(c))
            swatch_grid.addWidget(btn, i // 9, i % 9)
            self._palette_buttons.append((btn, rgba))
        palette_layout.addLayout(swatch_grid)
        recent_row = QHBoxLayout()
        recent_row.setSpacing(4)
        recent_row.addWidget(make_label("最近使用", "hint"))
        self._recent_row = recent_row
        recent_row.addStretch(1)
        palette_layout.addLayout(recent_row)
        root.addWidget(self._palette_wrap)

        self._image_wrap = QWidget()
        image_layout = QVBoxLayout(self._image_wrap)
        image_layout.setContentsMargins(0, 0, 0, 0)
        image_layout.setSpacing(4)
        pattern_grid = QGridLayout()
        pattern_grid.setHorizontalSpacing(5)
        pattern_grid.setVerticalSpacing(5)
        self.upload_btn = QPushButton("上传")
        self.upload_btn.setFixedSize(48, 48)
        self.upload_btn.setToolTip("上传自定义前景图（PNG / JPG / WebP）")
        self.upload_btn.clicked.connect(self._pick_image)
        pattern_grid.addWidget(self.upload_btn, 0, 0)
        self._pattern_buttons: list[QPushButton] = []
        for i, (label, _key) in enumerate(FOREGROUND_PATTERNS):
            btn = QPushButton()
            btn.setFixedSize(48, 48)
            btn.setIcon(_pattern_icon(i, 40))
            btn.setIconSize(QSize(40, 40))
            btn.setToolTip(label)
            btn.setCursor(Qt.CursorShape.PointingHandCursor)
            btn.clicked.connect(lambda _checked=False, idx=i: self._select_pattern(idx))
            pattern_grid.addWidget(btn, (i + 1) // 6, (i + 1) % 6)
            self._pattern_buttons.append(btn)
        image_layout.addLayout(pattern_grid)
        self.image_hint = make_label("可选择内置图案，或点击“上传”使用自定义图片", "hint")
        self.image_hint.setWordWrap(True)
        image_layout.addWidget(self.image_hint)
        root.addWidget(self._image_wrap)

        self.mode_combo.currentIndexChanged.connect(self._on_mode_changed)
        self.direction_combo.currentIndexChanged.connect(self._on_direction_changed)
        self.angle_spin.valueChanged.connect(self._on_angle_changed)
        self.palette_target.currentIndexChanged.connect(self._on_any)
        self.set_fill(initial, notify=False)

    # ---- FillEditor API
    def mode(self) -> str:
        return str(self.mode_combo.currentData() or "solid")

    def fill(self) -> ColorFill:
        mode = self.mode()
        c1 = self.color1_btn.color()
        c2 = self.color2_btn.color()
        if mode == "image":
            image = self._custom_image if self._custom_image is not None else (self._image_path or None)
            return foreground(pattern=self._selected_pattern if image is None else None,
                              image=image, fallback=c1)
        if mode == "gradient":
            if self._center:
                return radial_gradient(c1, c2)
            return gradient(c1, c2, float(self.angle_spin.value()))
        return solid(c1)

    def set_fill(self, fill: ColorFill, notify: bool = False) -> None:
        self._setting = True
        try:
            mode = fill.mode
            if mode in ("radial",):
                combo_mode = "gradient"
                self._center = True
            elif mode == "gradient":
                combo_mode = "gradient"
                self._center = False
            elif mode == "image":
                combo_mode = "image"
                self._center = False
            else:
                combo_mode = "solid"
                self._center = False
            blockers = [
                QSignalBlocker(self.mode_combo), QSignalBlocker(self.direction_combo),
                QSignalBlocker(self.angle_spin), QSignalBlocker(self.palette_target),
            ]
            idx = self.mode_combo.findData(combo_mode)
            if idx >= 0:
                self.mode_combo.setCurrentIndex(idx)
            self.color1_btn.set_color(fill.color1)
            self.color2_btn.set_color(fill.color2)
            if mode == "image":
                self._selected_pattern = int(fill.pattern or 0) % len(FOREGROUND_PATTERNS)
                if isinstance(fill.image, (str, Path)):
                    self._image_path = str(fill.image)
                    self._custom_image = None
                elif fill.image is not None:
                    self._custom_image = fill.image
                    self._image_path = ""
                else:
                    self._image_path = ""
                    self._custom_image = None
            else:
                self._selected_pattern = 0
                self._image_path = ""
                self._custom_image = None
            self._sync_direction_from_angle(float(fill.angle))
            self.angle_spin.setValue(int(round(float(fill.angle))) % 361)
            del blockers
        finally:
            self._setting = False
        self._update_visibility()
        self._update_pattern_selection()
        self._update_palette_selection()
        if notify and callable(self._on_change):
            self._on_change()

    def sync_enabled(self) -> None:
        self._update_visibility()

    # ---- internal
    def _sync_direction_from_angle(self, angle: float) -> None:
        if self._center:
            key = "center"
        else:
            norm = abs(angle) % 180.0
            if abs(norm - 90.0) <= 22.5:
                key = "vertical"
            elif norm <= 22.5 or norm >= 157.5:
                key = "horizontal"
            else:
                key = "diagonal"
        idx = self.direction_combo.findData(key)
        if idx >= 0:
            with QSignalBlocker(self.direction_combo):
                self.direction_combo.setCurrentIndex(idx)

    def _update_visibility(self) -> None:
        mode = self.mode()
        gradient = mode == "gradient"
        image = mode == "image"
        self.color1_btn.setVisible(not image)
        self._arrow_label.setVisible(gradient)
        self.color2_btn.setVisible(gradient)
        self.custom_color_btn.setVisible(not image)
        direction_visible = gradient and not self._center
        self._gradient_wrap.setVisible(direction_visible)
        self._palette_wrap.setVisible(not image)
        self._image_wrap.setVisible(image)
        for widget in (self._direction_label, self.direction_combo,
                       self._angle_label, self.angle_spin):
            set_active(widget, direction_visible)
        if not gradient:
            with QSignalBlocker(self.palette_target):
                self.palette_target.setCurrentIndex(0)
        set_active(self._palette_target_label, gradient)
        set_active(self.palette_target, gradient)

    def _update_palette_selection(self) -> None:
        try:
            _target, active = self._active_color_target()
            active_rgba = active.color()
        except Exception:  # noqa: BLE001
            return
        for btn, rgba in self._palette_buttons:
            selected = tuple(rgba) == tuple(active_rgba)
            border = "2px solid #2563EB" if selected else "1px solid rgba(100,110,125,0.4)"
            btn.setStyleSheet(
                f"QPushButton {{ background: {_hex(rgba)}; border: {border};"
                " border-radius: 4px; padding: 0; }"
                "QPushButton:hover { border: 2px solid #60A5FA; }"
            )

    def _update_pattern_selection(self) -> None:
        for i, btn in enumerate(self._pattern_buttons):
            selected = (self._custom_image is None and not self._image_path
                        and i == self._selected_pattern)
            border = "2px solid #2563EB" if selected else "1px solid rgba(120,130,150,0.35)"
            btn.setStyleSheet(
                f"QPushButton {{ border: {border}; border-radius: 6px; background: transparent; padding: 0; }}"
                "QPushButton:hover { border: 2px solid #60A5FA; }"
            )
        self.upload_btn.setStyleSheet(
            "QPushButton { border: 1px solid rgba(120,130,150,0.45); border-radius: 6px;"
            " background: transparent; color: palette(mid); }"
            "QPushButton:hover { border: 2px solid #60A5FA; }"
        )
        if self._image_path:
            self.image_hint.setText(f"自定义前景图：{Path(self._image_path).name}")
        elif self._custom_image is not None:
            self.image_hint.setText("自定义前景图")
        else:
            label = FOREGROUND_PATTERNS[self._selected_pattern][0]
            self.image_hint.setText(f"当前图案：{label}（可点击“上传”使用自定义图片）")

    def _on_any(self, *_args: Any) -> None:
        if self._setting:
            return
        self._update_palette_selection()
        if callable(self._on_change):
            self._on_change()

    def _on_mode_changed(self, *_args: Any) -> None:
        if self._setting:
            return
        self._update_visibility()
        self._on_any()

    def _on_direction_changed(self, *_args: Any) -> None:
        if self._setting:
            return
        key = str(self.direction_combo.currentData() or "vertical")
        with QSignalBlocker(self.angle_spin):
            if key == "center":
                self._center = True
            else:
                self._center = False
                self.angle_spin.setValue({"vertical": 90, "horizontal": 0, "diagonal": 45}.get(key, 90))
        self._update_visibility()
        self._on_any()

    def _on_angle_changed(self, *_args: Any) -> None:
        if self._setting:
            return
        self._center = False
        self._sync_direction_from_angle(float(self.angle_spin.value()))
        self._update_visibility()
        self._on_any()

    def _active_color_target(self) -> Tuple[int, ColorButton]:
        target = int(self.palette_target.currentData() or 1) if self.mode() == "gradient" else 1
        return target, (self.color2_btn if target == 2 else self.color1_btn)

    def _apply_palette_color(self, rgba: Tuple[int, int, int, int]) -> None:
        _target, btn = self._active_color_target()
        btn.set_color(rgba)
        self._remember_color(rgba)
        self._update_palette_selection()
        self._on_any()

    def _remember_color(self, rgba: Tuple[int, int, int, int]) -> None:
        if rgba in self._recent_colors:
            self._recent_colors.remove(rgba)
        self._recent_colors.insert(0, rgba)
        self._recent_colors = self._recent_colors[:7]
        while self._recent_row.count() > 2:
            item = self._recent_row.takeAt(1)
            widget = item.widget()
            if widget is not None:
                widget.deleteLater()
        for i, color in enumerate(self._recent_colors):
            btn = QPushButton()
            btn.setFixedSize(20, 20)
            btn.setCursor(Qt.CursorShape.PointingHandCursor)
            btn.setToolTip(_hex(color).upper())
            btn.setStyleSheet(
                f"QPushButton {{ background: {_hex(color)}; border: 1px solid rgba(100,110,125,0.4);"
                " border-radius: 4px; padding: 0; }"
            )
            btn.clicked.connect(lambda _checked=False, c=color: self._apply_palette_color(c))
            self._recent_row.insertWidget(self._recent_row.count() - 1, btn)

    def _pick_custom_color(self) -> None:
        _target, btn = self._active_color_target()
        r, g, b, _a = btn.color()
        picked = QColorDialog.getColor(QColor(r, g, b), self, "选择颜色")
        if picked.isValid():
            rgba = (picked.red(), picked.green(), picked.blue(), 255)
            btn.set_color(rgba)
            self._remember_color(rgba)
            self._on_any()

    def _select_pattern(self, index: int) -> None:
        self._selected_pattern = index
        self._custom_image = None
        self._image_path = ""
        self._update_pattern_selection()
        self._on_any()

    def _pick_image(self) -> None:
        path, _ = QFileDialog.getOpenFileName(
            self, "选择前景图", "",
            "图片文件 (*.png *.jpg *.jpeg *.webp *.bmp *.tif *.tiff);;所有文件 (*)",
        )
        if not path:
            return
        self._image_path = path
        self._custom_image = None
        self._update_pattern_selection()
        self._on_any()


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
        self.setAcceptDrops(True)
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
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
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
        set_active(self.save_btn, False)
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

    def _refresh_shape_icons(self) -> None:
        """按当前主题刷新码点与码眼下拉框的形状示意图。"""
        color = _shape_icon_color()
        for idx, (_label, key) in enumerate(MODULE_SHAPES):
            self.qr_module.setItemIcon(idx, _module_shape_icon(key, _MODULE_ICON_SIZE, color))
        for idx, (_key, _label, frame, ball) in enumerate(EYE_STYLE_PRESETS):
            self.qr_eye.setItemIcon(idx, _eye_shape_icon(frame, ball, 16, color))
        for combo in (self.qr_module, self.qr_eye):
            combo.update()
            view = combo.view()
            if view is not None:
                view.viewport().update()

    def on_theme_changed(self) -> None:
        if hasattr(self, "qr_module") and hasattr(self, "qr_eye"):
            self._refresh_shape_icons()

    def _build_qr_shape_grid(self) -> QGridLayout:
        grid = self._grid()
        self.qr_module = self._combo(MODULE_SHAPES, "square")
        self.qr_eye = self._combo(EYE_SHAPE_OPTIONS, "square")
        self.qr_module.setIconSize(QSize(_MODULE_ICON_SIZE, _MODULE_ICON_SIZE))
        self.qr_eye.setIconSize(QSize(16, 16))
        # 收紧码点/码眼下拉列表行高，避免图标缩小后列表仍显得偏高。
        for combo in (self.qr_module, self.qr_eye):
            delegate = _CompactComboItemDelegate(_MODULE_ICON_ROW_HEIGHT, combo.view())
            combo.view().setItemDelegate(delegate)
        self._refresh_shape_icons()
        # 兼容旧接口：保留隐藏的外框/内点两段式选择，由组合码眼样式同步。
        self.qr_frame = QComboBox()
        self.qr_ball = QComboBox()
        # 隐藏兼容下拉框的数据必须是真实形状键（如 circle / rounded_bold），
        # 不能复用 EYE_SHAPE_OPTIONS（那是 13 种码眼预设键，缺少 circle、rounded 等形状）。
        for label, key in EYE_SHAPE_CHOICES:
            self.qr_frame.addItem(label, key)
            self.qr_ball.addItem(label, key)
        self.qr_frame.setCurrentIndex(max(0, self.qr_frame.findData("square")))
        self.qr_ball.setCurrentIndex(max(0, self.qr_ball.findData("square")))
        self.qr_frame.hide()
        self.qr_ball.hide()
        self._cell(grid, 0, "码点形状", self.qr_module, "码眼形状", self.qr_eye)
        self.qr_module.currentIndexChanged.connect(self._on_style_edited)
        self.qr_eye.currentIndexChanged.connect(self._on_eye_style_changed)
        self.qr_frame.currentIndexChanged.connect(self._on_eye_parts_changed)
        self.qr_ball.currentIndexChanged.connect(self._on_eye_parts_changed)
        return grid

    def _on_eye_style_changed(self, *_args: Any) -> None:
        if self._applying:
            return
        key = str(self.qr_eye.currentData() or "square")
        frame, ball = EYE_STYLE_FRAME_BALL.get(key, ("square", "square"))
        with QSignalBlocker(self.qr_frame), QSignalBlocker(self.qr_ball):
            self._set_combo_data(self.qr_frame, frame)
            self._set_combo_data(self.qr_ball, ball)
        self._on_style_edited()

    def _on_eye_parts_changed(self, *_args: Any) -> None:
        if self._applying:
            return
        self._sync_eye_combo_from_parts()
        self._on_style_edited()

    def _sync_eye_combo_from_parts(self) -> None:
        frame = str(self.qr_frame.currentData() or "square")
        ball = str(self.qr_ball.currentData() or "square")
        key = ""
        for k, _label, f, b in EYE_STYLE_PRESETS:
            if f == frame and b == ball:
                key = k
                break
        if not key:
            for k, _label, f, _b in EYE_STYLE_PRESETS:
                if f == frame:
                    key = k
                    break
        if not key:
            key = "square"
        with QSignalBlocker(self.qr_eye):
            self._set_combo_data(self.qr_eye, key)

    def _build_qr_color_grid(self) -> QGridLayout:
        grid = self._grid()
        # 码颜色：纯色 / 渐变色 / 前景图
        self.dot_editor = FillEditor(solid((0, 0, 0)), self._on_style_edited, self)
        self.dot_mode = self.dot_editor.mode_combo
        self.dot_color = self.dot_editor.color1_btn
        self.dot_color2 = self.dot_editor.color2_btn
        self.dot_angle = self.dot_editor.angle_spin
        self.dot_direction = self.dot_editor.direction_combo
        self.dot_color.setToolTip("码点填充颜色 1")
        self.dot_color2.setToolTip("码点渐变结束颜色")
        dot_label = make_label("码颜色", "muted")
        dot_label.setContentsMargins(0, 6, 0, 0)
        grid.addWidget(dot_label, 0, 0, Qt.AlignmentFlag.AlignTop)
        grid.addWidget(self.dot_editor, 0, 1, 1, 3)

        # 自定义码眼颜色
        self.custom_eye = QCheckBox("自定义码眼颜色")
        self.eye_frame_color = ColorButton((0, 0, 0, 255), self._on_style_edited)
        self.eye_ball_color = ColorButton((0, 0, 0, 255), self._on_style_edited)
        eye_row = QHBoxLayout()
        eye_row.setSpacing(8)
        eye_row.addWidget(self.custom_eye)
        self.eye_frame_label = make_label("码外眼颜色", "hint")
        self.eye_ball_label = make_label("码内眼颜色", "hint")
        eye_row.addWidget(self.eye_frame_label)
        eye_row.addWidget(self.eye_frame_color)
        eye_row.addWidget(self.eye_ball_label)
        eye_row.addWidget(self.eye_ball_color)
        eye_row.addStretch(1)
        grid.addLayout(eye_row, 1, 0, 1, 4)

        # 码背景色：同样支持纯色 / 渐变色 / 前景图
        self.bg_editor = FillEditor(solid((255, 255, 255)), self._on_style_edited, self)
        self.bg_color = self.bg_editor.color1_btn
        self.bg_color.setToolTip("码背景颜色 1")
        bg_label = make_label("码背景色", "muted")
        bg_label.setContentsMargins(0, 6, 0, 0)
        grid.addWidget(bg_label, 2, 0, Qt.AlignmentFlag.AlignTop)
        grid.addWidget(self.bg_editor, 2, 1, 1, 3)

        self.qr_quiet = self._spin(0, 16, 4, " 模块", 84)
        self.qr_pixel = self._spin(120, 4096, 600, " px", 96)
        self._cell(grid, 3, "静区边距", self.qr_quiet, "导出边长", self.qr_pixel)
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
        self.logo_edit = ImageDropLineEdit()
        self.logo_edit.setObjectName("dropTarget")
        self.logo_edit.setProperty("dragActive", False)
        self.logo_edit.setPlaceholderText("拖拽图片到此处，或点击“选择”作为中心 Logo")
        self.logo_edit.setToolTip("支持将 PNG / JPG / WebP 图片直接拖拽到此输入框或本页面")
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
        self.logo_radius = self._spin(0, 50, 42, "%", 76)
        self.logo_radius.setToolTip("Logo 圆角占短边比例，仅“圆角”形状生效：0% 直角，50% 接近圆形")
        self.logo_scale = self._spin(8, 32, 22, "%", 76)
        self.logo_padding = self._spin(0, 20, 6, "%", 76)
        self.logo_bg = ColorButton((255, 255, 255, 255), self._on_style_edited)
        self._cell(grid, 0, "Logo 形状", self.logo_shape, "Logo 占比", self.logo_scale)
        self.logo_radius_label = make_label("Logo 圆角", "muted")
        grid.addWidget(self.logo_radius_label, 1, 0)
        grid.addWidget(self.logo_radius, 1, 1)
        grid.addWidget(make_label("Logo 留白", "muted"), 1, 2)
        grid.addWidget(self.logo_padding, 1, 3)
        self._cell(grid, 2, "Logo 底色", self.logo_bg)
        layer.addLayout(grid)
        self.logo_shape.currentIndexChanged.connect(self._on_logo_shape_changed)
        self.logo_radius.valueChanged.connect(self._on_style_edited)
        self.logo_scale.valueChanged.connect(self._on_style_edited)
        self.logo_padding.valueChanged.connect(self._on_style_edited)
        self._sync_logo_radius_enabled()
        return layer

    def _sync_logo_radius_enabled(self) -> None:
        rounded = str(self.logo_shape.currentData() or "") == "rounded"
        set_active(self.logo_radius_label, rounded)
        set_active(self.logo_radius, rounded)

    def _on_logo_shape_changed(self, *_args: Any) -> None:
        self._sync_logo_radius_enabled()
        self._on_style_edited()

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
            "qrcode": "二维码支持 14 种码点形状、13 种码眼样式、纯色/渐变/前景图填充、自定义码眼颜色、背景、Logo、边距、容错、版本与掩码等样式。",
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
            with QSignalBlocker(self.qr_frame), QSignalBlocker(self.qr_ball):
                self._set_combo_data(self.qr_frame, style.eye_frame_shape)
                self._set_combo_data(self.qr_ball, style.eye_ball_shape)
            self._sync_eye_combo_from_parts()
            self.dot_editor.set_fill(style.dot_fill)
            self.custom_eye.setChecked(bool(style.custom_eye_colors))
            self.eye_frame_color.set_color(style.eye_frame_fill.color1)
            self.eye_ball_color.set_color(style.eye_ball_fill.color1)
            self.bg_editor.set_fill(style.background_fill)
            self._set_combo_data(self.logo_shape, style.logo_shape)
            self.logo_radius.setValue(int(round(style.logo_corner_radius * 100)))
            self.logo_scale.setValue(int(round(style.logo_scale * 100)))
            self.logo_padding.setValue(int(round(style.logo_padding * 100)))
            self.logo_bg.set_color(style.logo_background)
        finally:
            self._applying = False
        self._sync_eye_enabled()
        self._sync_logo_radius_enabled()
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
        for widget in (self.eye_frame_label, self.eye_frame_color,
                       self.eye_ball_label, self.eye_ball_color):
            set_active(widget, enabled)
        self.dot_editor.sync_enabled()
        self.bg_editor.sync_enabled()

    def _set_logo_path(self, path: str) -> bool:
        """设置 Logo 图片路径；仅接受存在的图片文件。"""
        target = Path(str(path)).expanduser()
        if not target.is_file() or not is_image_path(target):
            return False
        if self.kind_combo.currentData() != "qrcode":
            self.kind_combo.setCurrentIndex(max(0, self.kind_combo.findData("qrcode")))
        self.logo_edit.setText(str(target))
        return True

    def _pick_logo(self) -> None:
        path, _ = QFileDialog.getOpenFileName(
            self, "选择 Logo 图片", self.logo_edit.text().strip(),
            "图片文件 (*.png *.jpg *.jpeg *.webp *.bmp *.tif *.tiff *.gif);;所有文件 (*)",
        )
        if path:
            self.logo_edit.setText(path)

    # ---- 拖拽：图片可作为 Logo 直接拖入输入框或页面任意位置
    def _drop_image_paths(self, mime: Any) -> list[str]:
        paths: list[str] = []
        if mime is None:
            return paths
        if mime.hasUrls():
            paths.extend(url.toLocalFile() for url in mime.urls() if url.isLocalFile())
        elif mime.hasText():
            paths.extend(parse_drop_paths(self, mime.text()))
        return [str(Path(p).expanduser()) for p in paths
                if p and Path(p).expanduser().is_file() and is_image_path(p)]

    def dragEnterEvent(self, event) -> None:  # noqa: N802
        if self._drop_image_paths(event.mimeData()):
            event.acceptProposedAction()
        else:
            event.ignore()

    def dragMoveEvent(self, event) -> None:  # noqa: N802
        if self._drop_image_paths(event.mimeData()):
            event.acceptProposedAction()
        else:
            event.ignore()

    def dropEvent(self, event) -> None:  # noqa: N802
        images = self._drop_image_paths(event.mimeData())
        if images and self._set_logo_path(images[0]):
            event.acceptProposedAction()
        else:
            event.ignore()

    def on_drop_paths(self, paths: list[str]) -> bool:
        for raw in paths:
            target = Path(str(raw)).expanduser()
            if target.is_file() and is_image_path(target):
                return self._set_logo_path(str(target))
        return False

    def _schedule_preview(self, *_args: Any) -> None:
        if self._applying:
            return
        self._preview_timer.start()

    # ------------------------------------------------------------------ 参数收集
    def _qr_style(self) -> QRCodeStyle:
        dot_fill = self.dot_editor.fill()
        custom_eye = self.custom_eye.isChecked()
        frame_color = self.eye_frame_color.color() if custom_eye else dot_fill.color1
        ball_color = self.eye_ball_color.color() if custom_eye else dot_fill.color1
        return QRCodeStyle(
            module_shape=str(self.qr_module.currentData() or "square"),
            eye_frame_shape=str(self.qr_frame.currentData() or "square"),
            eye_ball_shape=str(self.qr_ball.currentData() or "square"),
            dot_fill=dot_fill,
            custom_eye_colors=custom_eye,
            eye_frame_fill=solid(frame_color),
            eye_ball_fill=solid(ball_color),
            background_fill=self.bg_editor.fill(),
            logo_shape=str(self.logo_shape.currentData() or "rounded"),
            logo_corner_radius=self.logo_radius.value() / 100.0,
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
            set_active(self.save_btn, False)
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
            set_active(self.save_btn, False)
            return

        self._last_error = ""
        show_error(self.error_label, "")
        self._last_image = image
        self.preview.set_image(image)
        set_active(self.save_btn, True)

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