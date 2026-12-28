"""PySide6 图形界面公共组件：主题、卡片、路径选择、预览、结果面板与通用工具。"""

from __future__ import annotations

import io
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Iterable, Optional

from PIL import Image
from PySide6.QtCore import Qt, QSize, Signal
from PySide6.QtGui import QGuiApplication, QImage, QPixmap
from PySide6.QtWidgets import (
    QApplication, QComboBox, QDialog, QFileDialog, QFrame, QHBoxLayout, QLabel,
    QLineEdit, QPlainTextEdit, QPushButton, QSizePolicy, QVBoxLayout, QWidget,
)

from .._image import load_image, save_image

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff", ".gif", ".heic"}


# ---------------------------------------------------------------------------- 基础工具
def is_image_path(path: str | Path) -> bool:
    try:
        return Path(path).suffix.lower() in IMAGE_EXTS
    except Exception:  # noqa: BLE001
        return False


def first_image_path(paths: Iterable[str]) -> str:
    for item in paths:
        if item and Path(item).is_file() and is_image_path(item):
            return str(Path(item).resolve())
    return ""


def format_bytes(size: int | float) -> str:
    value = float(size)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024.0
    return f"{value:.1f} TB"


def parse_int(value: Any, name: str = "整数", minimum: Optional[int] = None,
              maximum: Optional[int] = None) -> int:
    try:
        text = str(value).strip()
        number = int(text)
    except Exception as exc:  # noqa: BLE001
        raise ValueError(f"{name} 需为整数") from exc
    if minimum is not None and number < minimum:
        raise ValueError(f"{name} 不能小于 {minimum}")
    if maximum is not None and number > maximum:
        raise ValueError(f"{name} 不能大于 {maximum}")
    return number


def parse_float(value: Any, name: str = "数值") -> float:
    try:
        return float(str(value).strip())
    except Exception as exc:  # noqa: BLE001
        raise ValueError(f"{name} 需为数字") from exc


def parse_size(text: str, name: str = "尺寸") -> tuple[int, int]:
    raw = str(text).strip().lower().replace("×", "x")
    parts = [p.strip() for p in re.split(r"x|\*|,", raw) if p.strip()]
    if len(parts) != 2:
        raise ValueError(f"{name} 格式应为 宽x高")
    return parse_int(parts[0], f"{name}宽度", 1), parse_int(parts[1], f"{name}高度", 1)


def q(value: str) -> str:
    return json.dumps(str(value), ensure_ascii=False)


def copy_to_clipboard(_parent: Any, text: str) -> None:
    clipboard = QGuiApplication.clipboard()
    if clipboard is not None:
        clipboard.setText(text)


def open_path_external(path: str | Path) -> bool:
    target = Path(path).expanduser()
    try:
        if sys.platform == "darwin":
            subprocess.Popen(["open", str(target)])
        elif os.name == "nt":
            os.startfile(str(target))  # type: ignore[attr-defined]
        else:
            subprocess.Popen(["xdg-open", str(target)])
        return True
    except Exception:  # noqa: BLE001
        return False


def save_image_smart(image: Image.Image, path: str | Path) -> str:
    target = Path(path).expanduser()
    if not target.suffix:
        target = target.with_suffix(".png")
    target.parent.mkdir(parents=True, exist_ok=True)
    suffix = target.suffix.lower()
    img = image
    if img.mode not in ("RGB", "RGBA", "L"):
        img = img.convert("RGBA")
    if suffix in (".jpg", ".jpeg") and img.mode == "RGBA":
        background = Image.new("RGB", img.size, (255, 255, 255))
        background.paste(img, mask=img.getchannel("A"))
        img = background
    save_image(img, str(target))
    return str(target)


def parse_drop_paths(_parent: Any = None, data: Any = None) -> list[str]:
    """解析拖拽数据（支持 file:// URI、花括号包裹的含空格路径文本）。"""
    if data is None:
        return []
    text = str(data).strip()
    if not text:
        return []
    paths: list[str] = []
    # 花括号包裹的路径列表
    if "{" in text and "}" in text:
        for match in re.finditer(r"\{([^}]*)\}", text):
            raw = match.group(1).strip()
            if raw:
                paths.append(raw)
    else:
        for token in text.splitlines() if "\n" in text else [text]:
            token = token.strip()
            if token:
                paths.append(token)
    result: list[str] = []
    for raw in paths:
        if raw.startswith("file://"):
            from urllib.parse import unquote, urlparse
            parsed = urlparse(raw)
            raw = unquote(parsed.path)
        result.append(str(Path(raw).expanduser()))
    return result


def parse_key_values(text: str) -> list[tuple[str, str]]:
    pairs: list[tuple[str, str]] = []
    for line in str(text).splitlines():
        if "：" in line:
            key, value = line.split("：", 1)
        elif ":" in line:
            key, value = line.split(":", 1)
        else:
            continue
        pairs.append((key.strip(), value.strip()))
    return pairs


def pil_to_qpixmap(image: Image.Image, max_size: tuple[int, int] = (1400, 1400)) -> QPixmap:
    img = image.convert("RGBA")
    img.thumbnail(max_size, Image.Resampling.LANCZOS)
    data = img.tobytes("raw", "RGBA")
    qimg = QImage(data, img.width, img.height, img.width * 4, QImage.Format.Format_RGBA8888).copy()
    return QPixmap.fromImage(qimg)


def load_preview(image_source: Any, max_size: tuple[int, int] = (1400, 1400)) -> tuple[QPixmap, Image.Image]:
    if isinstance(image_source, Image.Image):
        img = image_source.copy()
    elif isinstance(image_source, (bytes, bytearray)):
        img = Image.open(io.BytesIO(image_source))
        img.load()
    else:
        img = Image.open(str(image_source))
        img.load()
    return pil_to_qpixmap(img, max_size=max_size), img


# ---------------------------------------------------------------------------- 主题
LIGHT_PALETTE = {
    "bg": "#F4F6FA", "card": "#FFFFFF", "border": "#E3E8F0", "input": "#FFFFFF",
    "text": "#1B2430", "muted": "#6C7A90", "hint": "#8A96A8",
    "accent": "#2E6BE6", "accent_hover": "#2459C4", "accent_soft": "#EAF1FF",
    "success": "#138A55", "warning": "#B26A00", "error": "#C0392B",
    "sidebar": "#101827", "sidebar_text": "#F4F7FC", "sidebar_muted": "#93A1B8",
    "sidebar_active": "#22304A", "sidebar_hover": "#1A2539",
    "tree_alt": "#F8FAFD", "selection": "#DCE8FF",
}

DARK_PALETTE = {
    "bg": "#0F141D", "card": "#171E2A", "border": "#273244", "input": "#111823",
    "text": "#ECF1F8", "muted": "#A0AEC2", "hint": "#7E8CA2",
    "accent": "#5B8DEF", "accent_hover": "#78A2F5", "accent_soft": "#1E2D48",
    "success": "#42C98A", "warning": "#E3A34B", "error": "#F07167",
    "sidebar": "#0B1019", "sidebar_text": "#F4F7FC", "sidebar_muted": "#8493A9",
    "sidebar_active": "#1D2B43", "sidebar_hover": "#151F30",
    "tree_alt": "#131A24", "selection": "#263A5D",
}


class ThemeManager:
    """管理浅色 / 深色主题与全局 QSS。"""

    def __init__(self, app: QApplication, name: str = "light") -> None:
        self.app = app
        self.name = "dark" if name == "dark" else "light"
        try:
            app.setStyle("Fusion")
        except Exception:  # noqa: BLE001
            pass

    @property
    def palette(self) -> dict[str, str]:
        return DARK_PALETTE if self.name == "dark" else LIGHT_PALETTE

    def toggle(self) -> str:
        self.name = "light" if self.name == "dark" else "dark"
        self.apply()
        return self.name

    def apply(self) -> None:
        pal = self.palette
        qss = f"""
        QWidget {{ background: {pal['bg']}; color: {pal['text']}; font-size: 13px; }}
        QMainWindow, QDialog {{ background: {pal['bg']}; }}
        QFrame#card {{ background: {pal['card']}; border: 1px solid {pal['border']}; border-radius: 14px; }}
        QFrame#resultCard {{ background: {pal['card']}; border: 1px solid {pal['border']}; border-radius: 14px; }}
        QFrame#sidebar {{ background: {pal['sidebar']}; border: none; }}
        QLabel {{ background: transparent; }}
        QLabel#title {{ font-size: 21px; font-weight: 700; color: {pal['text']}; }}
        QLabel#subtitle {{ font-size: 12px; color: {pal['muted']}; }}
        QLabel#section {{ font-size: 14px; font-weight: 600; color: {pal['text']}; }}
        QLabel#muted {{ color: {pal['muted']}; font-size: 12px; }}
        QLabel#hint {{ color: {pal['hint']}; font-size: 12px; }}
        QLabel#error {{ color: {pal['error']}; font-size: 12px; }}
        QLabel#success {{ color: {pal['success']}; font-size: 12px; }}
        QLabel#warning {{ color: {pal['warning']}; font-size: 12px; }}
        QLabel#sidebarTitle {{ color: {pal['sidebar_text']}; font-size: 19px; font-weight: 700; }}
        QLabel#sidebarSub {{ color: {pal['sidebar_muted']}; font-size: 11px; }}
        QLabel#sidebarMuted {{ color: {pal['sidebar_muted']}; font-size: 11px; }}
        QPushButton {{ background: {pal['input']}; color: {pal['text']}; border: 1px solid {pal['border']};
                       border-radius: 8px; padding: 7px 14px; min-height: 18px; }}
        QPushButton:hover {{ border-color: {pal['accent']}; background: {pal['accent_soft']}; }}
        QPushButton:pressed {{ background: {pal['selection']}; }}
        QPushButton:disabled {{ color: {pal['hint']}; background: {pal['bg']}; border-color: {pal['border']}; }}
        QPushButton#primary {{ background: {pal['accent']}; color: #FFFFFF; border: none; font-weight: 600; padding: 9px 18px; }}
        QPushButton#primary:hover {{ background: {pal['accent_hover']}; }}
        QPushButton#primary:disabled {{ background: {pal['border']}; color: {pal['hint']}; }}
        QPushButton#ghost {{ background: transparent; border: 1px solid transparent; color: {pal['accent']}; padding: 5px 9px; }}
        QPushButton#ghost:hover {{ background: {pal['accent_soft']}; }}
        QPushButton#sidebarButton {{ background: transparent; color: {pal['sidebar_text']}; border: none;
                                     text-align: left; padding: 9px 12px; border-radius: 8px; font-size: 13px; }}
        QPushButton#sidebarButton:hover {{ background: {pal['sidebar_hover']}; }}
        QPushButton#sidebarButton:checked {{ background: {pal['sidebar_active']}; font-weight: 600; }}
        QPushButton#sidebarLink {{ background: transparent; color: {pal['sidebar_muted']}; border: none;
                                   text-align: left; padding: 7px 8px; }}
        QPushButton#sidebarLink:hover {{ color: {pal['sidebar_text']}; background: {pal['sidebar_hover']}; }}
        QLineEdit, QComboBox, QSpinBox, QDoubleSpinBox {{ background: {pal['input']}; color: {pal['text']};
            border: 1px solid {pal['border']}; border-radius: 8px; padding: 6px 8px; selection-background-color: {pal['accent']}; }}
        QLineEdit:focus, QComboBox:focus, QSpinBox:focus, QDoubleSpinBox:focus {{ border: 1px solid {pal['accent']}; }}
        QLineEdit:disabled, QComboBox:disabled, QSpinBox:disabled, QDoubleSpinBox:disabled {{ color: {pal['hint']}; background: {pal['bg']}; }}
        QPlainTextEdit, QTextEdit {{ background: {pal['input']}; color: {pal['text']}; border: 1px solid {pal['border']};
            border-radius: 10px; padding: 8px; selection-background-color: {pal['accent']}; }}
        QPlainTextEdit#code {{ font-family: Menlo, Consolas, monospace; font-size: 12px; }}
        QPlainTextEdit#log {{ font-family: Menlo, Consolas, monospace; font-size: 12px; }}
        QComboBox QAbstractItemView {{ background: {pal['card']}; color: {pal['text']}; border: 1px solid {pal['border']};
            selection-background-color: {pal['accent_soft']}; selection-color: {pal['text']}; }}
        QCheckBox, QRadioButton {{ spacing: 6px; background: transparent; }}
        QGroupBox {{ border: 1px solid {pal['border']}; border-radius: 12px; margin-top: 12px; padding: 12px 10px 10px 10px;
            background: {pal['card']}; font-weight: 600; }}
        QGroupBox::title {{ subcontrol-origin: margin; left: 12px; padding: 0 4px; color: {pal['muted']}; }}
        QTabWidget::pane {{ border: 1px solid {pal['border']}; border-radius: 10px; background: {pal['card']}; }}
        QTabBar::tab {{ background: transparent; color: {pal['muted']}; padding: 8px 16px; border-bottom: 2px solid transparent; }}
        QTabBar::tab:selected {{ color: {pal['accent']}; border-bottom: 2px solid {pal['accent']}; font-weight: 600; }}
        QTableWidget, QTreeWidget, QListWidget {{ background: {pal['card']}; alternate-background-color: {pal['tree_alt']};
            border: 1px solid {pal['border']}; border-radius: 10px; gridline-color: {pal['border']};
            selection-background-color: {pal['selection']}; selection-color: {pal['text']}; }}
        QHeaderView::section {{ background: {pal['bg']}; color: {pal['muted']}; padding: 6px; border: none;
            border-bottom: 1px solid {pal['border']}; font-weight: 600; }}
        QProgressBar {{ background: {pal['bg']}; border: 1px solid {pal['border']}; border-radius: 6px; text-align: center;
            height: 10px; color: transparent; }}
        QProgressBar::chunk {{ background: {pal['accent']}; border-radius: 5px; }}
        QScrollArea {{ border: none; background: transparent; }}
        QScrollBar:vertical {{ background: transparent; width: 8px; margin: 0; }}
        QScrollBar::handle:vertical {{ background: {pal['border']}; border-radius: 4px; min-height: 24px; }}
        QScrollBar::add-line, QScrollBar::sub-line {{ height: 0; }}
        QSplitter::handle {{ background: {pal['border']}; }}
        QToolTip {{ background: {pal['sidebar']}; color: {pal['sidebar_text']}; border: none; padding: 5px; }}
        """
        self.app.setStyleSheet(qss)
        pal_obj = self.app.palette()
        from PySide6.QtGui import QColor, QPalette
        palette = QPalette()
        palette.setColor(QPalette.ColorRole.Window, QColor(pal["bg"]))
        palette.setColor(QPalette.ColorRole.WindowText, QColor(pal["text"]))
        palette.setColor(QPalette.ColorRole.Base, QColor(pal["input"]))
        palette.setColor(QPalette.ColorRole.AlternateBase, QColor(pal["tree_alt"]))
        palette.setColor(QPalette.ColorRole.Text, QColor(pal["text"]))
        palette.setColor(QPalette.ColorRole.Button, QColor(pal["card"]))
        palette.setColor(QPalette.ColorRole.ButtonText, QColor(pal["text"]))
        palette.setColor(QPalette.ColorRole.Highlight, QColor(pal["accent"]))
        palette.setColor(QPalette.ColorRole.HighlightedText, QColor("#FFFFFF"))
        palette.setColor(QPalette.ColorRole.ToolTipBase, QColor(pal["sidebar"]))
        palette.setColor(QPalette.ColorRole.ToolTipText, QColor(pal["sidebar_text"]))
        self.app.setPalette(palette)
        del pal_obj


# ---------------------------------------------------------------------------- 通用组件
class BaseTab(QWidget):
    """所有功能页签的基类，提供 app / theme / config 访问与通用方法。"""

    title = ""

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent)
        self.app = app
        self.theme = app.theme
        self.config = app.config
        self.setObjectName("tabRoot")

    def toast(self, message: str, kind: str = "info") -> None:
        self.app.toast(message, kind)

    def log(self, message: str) -> None:
        self.app.log(message)

    def run_task(self, title: str, worker: Callable[[], Any],
                 on_success: Optional[Callable[[Any], None]] = None,
                 on_error: Optional[Callable[[Exception, str], None]] = None,
                 cancelable: bool = True) -> bool:
        return self.app.run_task(title, worker, on_success, on_error, cancelable)

    def on_drop_paths(self, paths: list[str]) -> bool:
        return False

    def on_current_image_changed(self, path: str) -> None:
        pass

    def focus_primary_path(self) -> bool:
        return False


class Card(QFrame):
    """带标题的圆角卡片容器。"""

    def __init__(self, title: str = "", parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setObjectName("card")
        self.outer = QVBoxLayout(self)
        self.outer.setContentsMargins(14, 12, 14, 12)
        self.outer.setSpacing(8)
        self.title_label: Optional[QLabel] = None
        if title:
            self.title_label = QLabel(title)
            self.title_label.setObjectName("section")
            self.outer.addWidget(self.title_label)
        self.body = QVBoxLayout()
        self.body.setContentsMargins(0, 0, 0, 0)
        self.body.setSpacing(8)
        self.outer.addLayout(self.body)


def make_button(text: str, kind: str = "secondary", on_click: Optional[Callable] = None) -> QPushButton:
    button = QPushButton(text)
    if kind == "primary":
        button.setObjectName("primary")
    elif kind == "ghost":
        button.setObjectName("ghost")
    if on_click is not None:
        button.clicked.connect(lambda _checked=False: on_click())
    return button


def make_label(text: str, kind: str = "") -> QLabel:
    label = QLabel(text)
    if kind:
        label.setObjectName(kind)
    return label


def make_text_edit(placeholder: str = "", readonly: bool = False, code: bool = False) -> QPlainTextEdit:
    edit = QPlainTextEdit()
    edit.setPlaceholderText(placeholder)
    edit.setReadOnly(readonly)
    if code:
        edit.setObjectName("code")
        edit.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
    return edit


class PathPicker(QWidget):
    """路径输入 + 浏览按钮 + 校验提示。"""

    pathChanged = Signal(str)

    def __init__(self, parent: Optional[QWidget] = None, label: str = "", mode: str = "open",
                 filetypes: Optional[list[tuple[str, str]]] = None,
                 on_change: Optional[Callable[[str], None]] = None,
                 placeholder: str = "") -> None:
        super().__init__(parent)
        self.mode = mode
        self.filetypes = filetypes or [("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic"),
                                       ("所有文件", "*")]
        self.on_change = on_change
        self._last_path = ""
        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(4)
        self.label = QLabel(label)
        self.label.setObjectName("muted")
        self.label.setVisible(bool(label))
        layout.addWidget(self.label)
        row = QHBoxLayout()
        row.setSpacing(6)
        self.edit = QLineEdit()
        self.edit.setPlaceholderText(placeholder or ("选择目录…" if mode == "dir" else "选择或输入路径…"))
        self.edit.textChanged.connect(self._on_text_changed)
        self.edit.editingFinished.connect(self._on_focus_out)
        self.button = QPushButton("浏览…")
        self.button.clicked.connect(self._browse)
        row.addWidget(self.edit, 1)
        row.addWidget(self.button)
        layout.addLayout(row)
        self.hint_label = QLabel("")
        self.hint_label.setObjectName("error")
        self.hint_label.setWordWrap(True)
        self.hint_label.setVisible(False)
        layout.addWidget(self.hint_label)

    @property
    def hint_var(self) -> QLabel:
        return self.hint_label

    def get(self) -> str:
        return self.edit.text().strip()

    def set(self, path: str, notify: bool = True) -> None:
        text = str(path or "")
        self._last_path = text
        self.edit.blockSignals(True)
        self.edit.setText(text)
        self.edit.blockSignals(False)
        if notify:
            self._notify()

    def set_error(self, message: str) -> None:
        self.hint_label.setText(message or "")
        self.hint_label.setObjectName("error" if message else "hint")
        self.hint_label.setVisible(bool(message))
        self._restyle_hint()

    def clear_error(self) -> None:
        self.set_error("")

    def set_hint(self, message: str) -> None:
        self.hint_label.setText(message or "")
        self.hint_label.setObjectName("hint")
        self.hint_label.setVisible(bool(message))
        self._restyle_hint()

    def _restyle_hint(self) -> None:
        self.hint_label.style().unpolish(self.hint_label)
        self.hint_label.style().polish(self.hint_label)

    def focus_entry(self) -> None:
        self.edit.setFocus()

    def _notify(self) -> None:
        value = self.get()
        self._last_path = value
        self.pathChanged.emit(value)
        if self.on_change is not None:
            try:
                self.on_change(value)
            except Exception:  # noqa: BLE001
                pass

    def _on_text_changed(self, _text: str) -> None:
        if self.get() != self._last_path:
            self._notify()

    def _on_focus_out(self) -> None:
        path = self.get()
        if not path:
            self.clear_error()
            return
        target = Path(path).expanduser()
        if self.mode == "open" and not target.exists():
            self.set_error("路径不存在，请检查后重试")
        elif self.mode == "open" and target.exists() and target.is_file() and not target.suffix:
            self.set_error("文件缺少扩展名，无法判断格式")
        elif self.mode == "save" and not target.suffix:
            self.set_hint("未填写扩展名时将默认保存为 .png")
        else:
            self.clear_error()

    def _browse(self) -> None:
        start = self.get()
        start_dir = str(Path(start).parent) if start and Path(start).exists() else (start if start and Path(start).is_dir() else "")
        if self.mode == "dir":
            chosen = QFileDialog.getExistingDirectory(self, "选择目录", start_dir or os.getcwd())
        elif self.mode == "save":
            chosen, _ = QFileDialog.getSaveFileName(self, "保存为", start or start_dir, ";;".join(
                f"{name} ({patterns})" for name, patterns in self.filetypes))
        else:
            chosen, _ = QFileDialog.getOpenFileName(self, "选择文件", start_dir or os.getcwd(), ";;".join(
                f"{name} ({patterns})" for name, patterns in self.filetypes))
        if chosen:
            self.set(chosen)


class ImageViewerDialog(QDialog):
    """大图查看对话框：支持键盘 ←/→（或 A/D）快速切换多张图片。"""

    def __init__(self, images: Iterable[Any], index: int = 0,
                 titles: Optional[Iterable[str]] = None,
                 on_index_changed: Optional[Callable[[int], None]] = None,
                 parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._images = list(images)
        self._titles = list(titles or [])
        self._on_index_changed = on_index_changed
        self._cache: dict[int, tuple[QPixmap, Image.Image]] = {}
        self._pixmap: Optional[QPixmap] = None
        self.current_index = 0
        self.setWindowTitle("图片查看")
        self.setModal(True)
        self.setSizeGripEnabled(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setStyleSheet(
            "QDialog { background: #0B0F17; }"
            "QLabel { color: #E8EEF8; }"
            "QPushButton { color: #EAF1FF; background: #1E293B; border: 1px solid #334155;"
            " border-radius: 8px; padding: 6px 14px; }"
            "QPushButton:hover { background: #2B3B52; }"
            "QPushButton:disabled { color: #64748B; }"
        )
        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)
        top = QHBoxLayout()
        top.setContentsMargins(14, 10, 14, 8)
        top.setSpacing(10)
        self.title_label = QLabel("")
        self.title_label.setStyleSheet("font-size: 15px; font-weight: 600;")
        self.title_label.setMinimumWidth(0)
        self.title_label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self.counter_label = QLabel("")
        self.counter_label.setStyleSheet("color: #94A3B8;")
        top.addWidget(self.title_label, 1)
        top.addWidget(self.counter_label)
        root.addLayout(top)
        self.image_label = QLabel("")
        self.image_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.image_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        self.image_label.setMinimumSize(480, 320)
        self.image_label.setStyleSheet("QLabel { color: #CBD5E1; font-size: 14px; }")
        root.addWidget(self.image_label, 1)
        bottom = QHBoxLayout()
        bottom.setContentsMargins(14, 8, 14, 12)
        bottom.setSpacing(8)
        self.hint_label = QLabel("")
        self.hint_label.setStyleSheet("color: #94A3B8;")
        self.prev_button = QPushButton("← 上一张")
        self.next_button = QPushButton("下一张 →")
        self.close_button = QPushButton("关闭 (Esc)")
        for button in (self.prev_button, self.next_button, self.close_button):
            button.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.prev_button.clicked.connect(lambda: self.step(-1))
        self.next_button.clicked.connect(lambda: self.step(1))
        self.close_button.clicked.connect(self.accept)
        bottom.addWidget(self.hint_label, 1)
        bottom.addWidget(self.prev_button)
        bottom.addWidget(self.next_button)
        bottom.addWidget(self.close_button)
        root.addLayout(bottom)
        self._initial_resize()
        self.set_index(index, notify=False)
        self.setFocus()

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self.setFocus()

    def _initial_resize(self) -> None:
        screen = QGuiApplication.primaryScreen()
        if screen is None:
            self.resize(1100, 760)
            return
        geo = screen.availableGeometry()
        width = min(max(720, int(geo.width() * 0.9)), max(640, geo.width() - 40))
        height = min(max(520, int(geo.height() * 0.85)), max(480, geo.height() - 60))
        self.resize(width, height)

    def set_index(self, index: int, notify: bool = True) -> None:
        count = len(self._images)
        if count == 0:
            self.current_index = 0
            self._pixmap = None
            self.title_label.setText("图片查看")
            self.counter_label.setText("")
            self.image_label.setText("没有可查看的图片")
            self.prev_button.setEnabled(False)
            self.next_button.setEnabled(False)
            return
        new_index = index % count
        self.current_index = new_index
        self._update_ui()
        if notify and self._on_index_changed is not None:
            try:
                self._on_index_changed(new_index)
            except Exception:  # noqa: BLE001
                pass

    def step(self, delta: int) -> None:
        if len(self._images) > 1:
            self.set_index(self.current_index + delta, notify=True)

    def _update_ui(self) -> None:
        count = len(self._images)
        index = self.current_index
        title = self._titles[index] if index < len(self._titles) and self._titles[index] else f"图片 {index + 1}"
        self.title_label.setText(str(title))
        self.title_label.setToolTip(str(title))
        self.counter_label.setText(f"{index + 1} / {count}")
        multi = count > 1
        self.prev_button.setVisible(multi)
        self.next_button.setVisible(multi)
        self.hint_label.setText("← / → 或 A / D 快速切换 · Home / End 首尾 · Esc 关闭" if multi else "Esc 关闭")
        cached = self._cache.get(index)
        if cached is None:
            try:
                pixmap, img = load_preview(self._images[index], max_size=(2560, 2560))
            except Exception as exc:  # noqa: BLE001
                self._pixmap = None
                self.image_label.setPixmap(QPixmap())
                self.image_label.setText(f"无法加载图片：{exc}")
                return
            cached = (pixmap, img)
            self._cache[index] = cached
            while len(self._cache) > 8:
                self._cache.pop(next(iter(self._cache)))
        self._pixmap = cached[0]
        self._render()

    def _render(self) -> None:
        if self._pixmap is None or self._pixmap.isNull():
            return
        target = self.image_label.size()
        if target.width() <= 8 or target.height() <= 8:
            target = QSize(900, 600)
        scaled = self._pixmap.scaled(target, Qt.AspectRatioMode.KeepAspectRatio,
                                     Qt.TransformationMode.SmoothTransformation)
        self.image_label.setText("")
        self.image_label.setPixmap(scaled)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        self._render()

    def keyPressEvent(self, event) -> None:  # noqa: N802
        key = event.key()
        if key in (Qt.Key.Key_Left, Qt.Key.Key_Up, Qt.Key.Key_PageUp, Qt.Key.Key_A):
            self.step(-1)
            event.accept()
            return
        if key in (Qt.Key.Key_Right, Qt.Key.Key_Down, Qt.Key.Key_PageDown, Qt.Key.Key_D):
            self.step(1)
            event.accept()
            return
        if key == Qt.Key.Key_Home:
            self.set_index(0, notify=True)
            event.accept()
            return
        if key == Qt.Key.Key_End:
            self.set_index(len(self._images) - 1, notify=True)
            event.accept()
            return
        if key == Qt.Key.Key_Escape:
            self.accept()
            event.accept()
            return
        super().keyPressEvent(event)


class ImagePreview(QFrame):
    """自适应缩略预览组件，支持点击查看大图与键盘左右切换。"""

    def __init__(self, parent: Optional[QWidget] = None, min_height: int = 190) -> None:
        super().__init__(parent)
        self.setObjectName("card")
        self.setMinimumHeight(min_height)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 8, 8, 8)
        self.label = QLabel("暂无预览")
        self.label.setObjectName("hint")
        self.label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.label.setMinimumHeight(min_height - 16)
        self.label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.label)
        self.tip_label = QLabel("")
        self.tip_label.setObjectName("hint")
        self.tip_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.tip_label.setFixedHeight(16)
        self.tip_label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.tip_label)
        self.image: Optional[Image.Image] = None
        self._source_pil: Optional[Image.Image] = None
        self._source_pixmap: Optional[QPixmap] = None
        self._gallery_images: list[Any] = []
        self._gallery_titles: list[str] = []
        self._gallery_index = 0
        self._gallery_on_change: Optional[Callable[[int], None]] = None
        self._update_interactivity()

    def set_image(self, image: Any) -> None:
        pixmap, img = load_preview(image)
        self.image = img
        self._source_pil = img
        self._source_pixmap = pixmap
        self._gallery_images = []
        self._gallery_titles = []
        self._gallery_index = 0
        self._gallery_on_change = None
        self._update_interactivity()
        self._render()

    def set_gallery(self, images: Iterable[Any], current_index: int = 0,
                    titles: Optional[Iterable[str]] = None,
                    on_index_changed: Optional[Callable[[int], None]] = None) -> None:
        """设置多图切换列表；点击预览后可在查看器中用键盘左右切换。"""
        self._gallery_images = list(images)
        self._gallery_titles = list(titles or [])
        self._gallery_index = max(0, min(int(current_index), max(0, len(self._gallery_images) - 1)))
        self._gallery_on_change = on_index_changed
        self._update_interactivity()

    def viewer_data(self) -> tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]:
        if self._gallery_images:
            return list(self._gallery_images), self._gallery_index, list(self._gallery_titles), self._gallery_on_change
        if self._source_pil is not None:
            return [self._source_pil], 0, [], None
        return [], 0, [], None

    def _update_interactivity(self) -> None:
        images, _index, _titles, _callback = self.viewer_data()
        if images:
            self.setCursor(Qt.CursorShape.PointingHandCursor)
            tip = "点击查看大图"
            if len(images) > 1:
                tip += "，支持 ← / → 快速切换"
            self.setToolTip(tip)
            self.tip_label.setText("点击查看大图 · ← / → 快速切换" if len(images) > 1 else "点击查看大图")
        else:
            self.unsetCursor()
            self.setToolTip("")
            self.tip_label.setText("")

    def clear(self, message: str = "暂无预览") -> None:
        self.image = None
        self._source_pil = None
        self._source_pixmap = None
        self._gallery_images = []
        self._gallery_titles = []
        self._gallery_index = 0
        self._gallery_on_change = None
        self._update_interactivity()
        self.label.setPixmap(QPixmap())
        self.label.setText(message)

    def _open_viewer(self) -> None:
        images, index, titles, on_change = self.viewer_data()
        if not images:
            return
        dialog = ImageViewerDialog(images, index, titles=titles, on_index_changed=on_change, parent=self.window())
        dialog.exec()

    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton and self.viewer_data()[0]:
            self._open_viewer()
            event.accept()
            return
        super().mousePressEvent(event)

    def keyPressEvent(self, event) -> None:  # noqa: N802
        if event.key() in (Qt.Key.Key_Return, Qt.Key.Key_Enter, Qt.Key.Key_Space) and self.viewer_data()[0]:
            self._open_viewer()
            event.accept()
            return
        super().keyPressEvent(event)

    def _render(self) -> None:
        if self._source_pil is None:
            return
        pixmap = self._source_pixmap
        if pixmap is None or pixmap.isNull():
            self.clear("无法显示预览")
            return
        target = self.label.size()
        if target.width() <= 8 or target.height() <= 8:
            target = QSize(320, max(160, self.minimumHeight() - 16))
        scaled = self._source_pixmap.scaled(target, Qt.AspectRatioMode.KeepAspectRatio,
                                            Qt.TransformationMode.SmoothTransformation)
        self.label.setText("")
        self.label.setPixmap(scaled)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        self._render()


class ResultPanel(QFrame):
    """结果面板：状态、结果文本、技术明细、提示、复制按钮。"""

    def __init__(self, parent: Optional[QWidget] = None, height: int = 150,
                 show_copy: bool = True, placeholder: str = "", copy_text: str = "复制结果摘要") -> None:
        super().__init__(parent)
        self.setObjectName("card")
        self._placeholder = placeholder
        layer = QVBoxLayout(self)
        layer.setContentsMargins(12, 10, 12, 10)
        layer.setSpacing(6)
        header = QHBoxLayout()
        self.status_label = QLabel("就绪")
        self.status_label.setObjectName("muted")
        self.note_label = QLabel("")
        self.note_label.setObjectName("hint")
        header.addWidget(self.status_label)
        header.addWidget(self.note_label)
        header.addStretch(1)
        layer.addLayout(header)
        self.text_edit = make_text_edit(placeholder, readonly=True)
        self.text_edit.setMinimumHeight(height)
        if placeholder:
            self.text_edit.setPlainText("")
        layer.addWidget(self.text_edit)
        self.details_label = QLabel("")
        self.details_label.setObjectName("muted")
        self.details_label.setWordWrap(True)
        self.details_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self.details_label.setVisible(False)
        layer.addWidget(self.details_label)
        self.hint_label = QLabel("")
        self.hint_label.setObjectName("hint")
        self.hint_label.setWordWrap(True)
        self.hint_label.setVisible(False)
        layer.addWidget(self.hint_label)
        bottom = QHBoxLayout()
        bottom.addStretch(1)
        self.copy_button = make_button(copy_text, "ghost", self._copy)
        self.copy_button.setVisible(show_copy)
        bottom.addWidget(self.copy_button)
        layer.addLayout(bottom)
        self._details: list[tuple[str, str]] = []

    @property
    def text(self) -> QPlainTextEdit:
        return self.text_edit

    def _copy(self) -> None:
        text = self.summary()
        if text:
            copy_to_clipboard(self, text)
            parent = self.window()
            if hasattr(parent, "toast"):
                parent.toast("已复制结果" , "success")

    def set_status(self, kind: str, text: str) -> None:
        mapping = {"busy": "#2E6BE6", "success": "#138A55", "error": "#C0392B", "idle": "#6C7A90"}
        self.status_label.setText(text)
        self.status_label.setStyleSheet(f"color: {mapping.get(kind, mapping['idle'])}; font-weight: 600; background: transparent;")

    def set_note(self, text: str) -> None:
        self.note_label.setText(text or "")

    def set_result(self, text: str, placeholder: str = "") -> None:
        self.text_edit.setPlainText(text or "")
        self.text_edit.setPlaceholderText(placeholder or self._placeholder)

    def set_text(self, text: str) -> None:
        self.set_result(text)

    def get_text(self) -> str:
        return self.text_edit.toPlainText()

    def set_details(self, pairs: Iterable[tuple[str, str]] | str) -> None:
        if isinstance(pairs, str):
            pairs = parse_key_values(pairs)
        self._details = [(str(k), str(v)) for k, v in pairs if str(k)]
        self.details_label.setText("\n".join(f"{k}：{v}" for k, v in self._details))
        self.details_label.setToolTip(self.details_label.text())
        self.details_label.setVisible(bool(self._details))

    def set_hint(self, text: str) -> None:
        self.hint_label.setText(text or "")
        self.hint_label.setToolTip(text or "")
        self.hint_label.setVisible(bool(text))

    def summary(self) -> str:
        lines: list[str] = []
        result = self.get_text().strip()
        if result:
            lines.append(result)
        for key, value in self._details:
            lines.append(f"{key}：{value}")
        return "\n".join(lines)


class ToastLabel(QLabel):
    """主窗口顶部轻量提示条。"""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setVisible(False)
        self.setWordWrap(True)
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._timer = None

    def show_message(self, message: str, kind: str = "info", timeout_ms: int = 3200) -> None:
        from PySide6.QtCore import QTimer
        colors = {"success": "#138A55", "error": "#C0392B", "warning": "#B26A00"}
        color = colors.get(kind, "#2E6BE6")
        self.setText(str(message))
        self.setStyleSheet(
            f"background: {color}; color: white; border-radius: 8px; padding: 8px 14px; font-weight: 600;"
        )
        self.adjustSize()
        self.setVisible(True)
        self.raise_()
        if self._timer is not None:
            self._timer.stop()
        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timer.timeout.connect(lambda: self.setVisible(False))
        self._timer.start(timeout_ms)


def make_scroll_body(tab: QWidget, spacing: int = 10) -> QVBoxLayout:
    """为页签创建可垂直滚动的内容区，返回内容纵向布局。"""
    from PySide6.QtWidgets import QScrollArea
    outer = QVBoxLayout(tab)
    outer.setContentsMargins(0, 0, 0, 0)
    outer.setSpacing(0)
    scroll = QScrollArea()
    scroll.setWidgetResizable(True)
    scroll.setFrameShape(QFrame.Shape.NoFrame)
    scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
    content = QWidget()
    content.setObjectName("tabContent")
    body = QVBoxLayout(content)
    body.setContentsMargins(20, 10, 20, 18)
    body.setSpacing(spacing)
    scroll.setWidget(content)
    outer.addWidget(scroll)
    return body


def show_error(box: QLabel, message: str) -> None:
    box.setText(message or "")
    box.setObjectName("error" if message else "hint")
    box.setVisible(bool(message))
    try:
        box.style().unpolish(box)
        box.style().polish(box)
    except Exception:  # noqa: BLE001
        pass


def set_label_kind(label: QLabel, kind: str) -> None:
    label.setObjectName(kind)
    try:
        label.style().unpolish(label)
        label.style().polish(label)
    except Exception:  # noqa: BLE001
        pass
