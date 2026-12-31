"""PySide6 图形界面公共组件：主题、卡片、路径选择、预览、结果面板与通用工具。"""

from __future__ import annotations

import io
import json
import os
import re
import shutil
import subprocess
import sys
from collections import OrderedDict
from pathlib import Path
from typing import Any, Callable, Iterable, Optional

from PIL import Image
from PySide6.QtCore import QEvent, Qt, QSize, QTimer, Signal
from PySide6.QtGui import QColor, QGuiApplication, QIcon, QImage, QPainter, QPixmap
from PySide6.QtWidgets import (
    QAbstractItemView, QApplication, QComboBox, QDialog, QFileDialog, QFrame,
    QHBoxLayout, QHeaderView, QLabel, QLineEdit, QListView, QListWidget, QListWidgetItem,
    QPlainTextEdit, QPushButton, QScrollArea, QSizePolicy, QSpinBox, QTreeWidget,
    QVBoxLayout, QWidget,
)

from .._image import load_image, save_image

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff", ".gif", ".heic"}
ASSETS_DIR = Path(__file__).resolve().parent / "assets"
_ASSET_PIXMAP_CACHE: dict[tuple[str, int, int], QPixmap] = {}
_ASSET_ICON_CACHE: dict[tuple[str, str], QIcon] = {}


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


def set_active(widget: QWidget, active: bool) -> None:
    """按状态同步控件的启用与显隐：对应状态显示并启用，其余状态隐藏且禁用。"""
    active = bool(active)
    widget.setEnabled(active)
    widget.setVisible(active)


def make_columns_resizable(tree: QTreeWidget, widths: Optional[list[int]] = None) -> None:
    """让表格每一列都可由用户拖动表头分隔线调整宽度（取消自适应/拉伸列）。"""
    header = tree.header()
    if header is None:
        return
    header.setStretchLastSection(False)
    for col in range(tree.columnCount()):
        header.setSectionResizeMode(col, QHeaderView.ResizeMode.Interactive)
    if widths:
        for col, width in enumerate(widths[:tree.columnCount()]):
            tree.setColumnWidth(col, int(width))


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


def save_image_to_path(source: Any, path: str | Path) -> str:
    """把本地图片路径或 Pillow 图像另存到指定路径，返回实际保存路径。

    - 源文件与目标后缀一致时直接复制原始字节，避免二次编码损失；
    - 后缀不同时按目标格式转换保存，JPG 自动白底合成透明通道。
    """
    target = Path(path).expanduser()
    if not target.suffix:
        suffix = Path(str(source)).suffix if isinstance(source, (str, Path)) else ""
        target = target.with_suffix(suffix or ".png")
    target.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(source, Image.Image):
        return save_image_smart(source, target)
    if isinstance(source, (bytes, bytearray, memoryview)):
        with Image.open(io.BytesIO(bytes(source))) as img:
            img.load()
            return save_image_smart(img, target)
    src = Path(str(source)).expanduser()
    if not src.is_file():
        raise FileNotFoundError(f"图片不存在：{src}")
    if src.suffix.lower() == target.suffix.lower():
        if src.resolve() != target.resolve():
            shutil.copy2(src, target)
        return str(target)
    with Image.open(src) as img:
        img.load()
        return save_image_smart(img, target)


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


# ---------------------------------------------------------------------------- 图片资源与缓存
def asset_path(name: str) -> Path:
    return ASSETS_DIR / name


def asset_pixmap(name: str, width: int = 0, height: int = 0) -> QPixmap:
    """加载并缓存 GUI 图片资源；可选等比缩放。"""
    key = (str(name), int(width), int(height))
    cached = _ASSET_PIXMAP_CACHE.get(key)
    if cached is not None:
        return cached
    path = asset_path(str(name))
    pixmap = QPixmap(str(path)) if path.is_file() else QPixmap()
    if not pixmap.isNull() and width > 0 and height > 0 and (pixmap.width() > width or pixmap.height() > height):
        pixmap = pixmap.scaled(width, height, Qt.AspectRatioMode.KeepAspectRatio,
                               Qt.TransformationMode.SmoothTransformation)
    _ASSET_PIXMAP_CACHE[key] = pixmap
    return pixmap


def asset_icon(name: str, active_name: str = "") -> QIcon:
    """加载图片为 QIcon，可同时提供选中态图片用于 checkable 按钮。"""
    key = (str(name), str(active_name))
    cached = _ASSET_ICON_CACHE.get(key)
    if cached is not None:
        return cached
    icon = QIcon()
    normal = asset_pixmap(name)
    if not normal.isNull():
        icon.addPixmap(normal, QIcon.Mode.Normal, QIcon.State.Off)
        icon.addPixmap(normal, QIcon.Mode.Active, QIcon.State.Off)
        icon.addPixmap(normal, QIcon.Mode.Selected, QIcon.State.Off)
    if active_name:
        active = asset_pixmap(active_name)
        if not active.isNull():
            icon.addPixmap(active, QIcon.Mode.Normal, QIcon.State.On)
            icon.addPixmap(active, QIcon.Mode.Active, QIcon.State.On)
            icon.addPixmap(active, QIcon.Mode.Selected, QIcon.State.On)
    _ASSET_ICON_CACHE[key] = icon
    return icon


def tinted_pixmap(name: str, color: str) -> QPixmap:
    """按颜色给透明底图标着色（保留原始 alpha 轮廓），结果带缓存。"""
    key = (str(name), str(color), "tint")
    cached = _ASSET_PIXMAP_CACHE.get(key)
    if cached is not None:
        return cached
    base = asset_pixmap(name)
    if base.isNull() or not color:
        _ASSET_PIXMAP_CACHE[key] = base
        return base
    result = QPixmap(base.size())
    result.fill(Qt.GlobalColor.transparent)
    painter = QPainter(result)
    painter.drawPixmap(0, 0, base)
    painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_SourceIn)
    painter.fillRect(result.rect(), QColor(color))
    painter.end()
    _ASSET_PIXMAP_CACHE[key] = result
    return result


def tinted_icon(name: str, color: str) -> QIcon:
    """加载单色图标并按当前主题颜色着色。"""
    key = (str(name), str(color), "tint-icon")
    cached = _ASSET_ICON_CACHE.get(key)  # type: ignore[arg-type]
    if cached is not None:
        return cached
    icon = QIcon()
    pixmap = tinted_pixmap(name, color)
    if not pixmap.isNull():
        for mode in (QIcon.Mode.Normal, QIcon.Mode.Active, QIcon.Mode.Selected, QIcon.Mode.Disabled):
            icon.addPixmap(pixmap, mode, QIcon.State.Off)
    _ASSET_ICON_CACHE[key] = icon  # type: ignore[index]
    return icon


def nav_icon(key: str, normal_color: str = "", active_color: str = "") -> QIcon:
    """侧边栏导航图标（含未选中/选中两种状态），可按主题传入着色。"""
    normal_name = f"nav_{key}.png"
    active_name = f"nav_{key}_active.png"
    if not asset_path(normal_name).is_file():
        fallback = {"codegen": "generate", "decode": "extract"}.get(key, "plugins")
        normal_name, active_name = f"nav_{fallback}.png", f"nav_{fallback}_active.png"
    if not normal_color and not active_color:
        return asset_icon(normal_name, active_name)
    cache_key = (normal_name, active_name, normal_color, active_color, "nav-tint")
    cached = _ASSET_ICON_CACHE.get(cache_key)  # type: ignore[arg-type]
    if cached is not None:
        return cached
    icon = QIcon()
    normal = tinted_pixmap(normal_name, normal_color or active_color)
    active = tinted_pixmap(active_name, active_color or normal_color)
    if not normal.isNull():
        for mode in (QIcon.Mode.Normal, QIcon.Mode.Active, QIcon.Mode.Selected):
            icon.addPixmap(normal, mode, QIcon.State.Off)
    if not active.isNull():
        for mode in (QIcon.Mode.Normal, QIcon.Mode.Active, QIcon.Mode.Selected):
            icon.addPixmap(active, mode, QIcon.State.On)
    _ASSET_ICON_CACHE[cache_key] = icon  # type: ignore[index]
    return icon


def pil_to_qpixmap(image: Image.Image, max_size: tuple[int, int] = (1400, 1400)) -> QPixmap:
    thumb = _downscaled_rgba(image, max_size, copy_first=True)
    return _rgba_to_qpixmap(thumb)


def _downscaled_rgba(image: Image.Image, max_size: tuple[int, int], copy_first: bool) -> Image.Image:
    """等比缩小并转为 RGBA；copy_first=True 时不修改调用方图像。"""
    img = image.copy() if copy_first else image
    if img.mode not in ("RGB", "RGBA", "L"):
        img = img.convert("RGBA")
    img.thumbnail((int(max_size[0]), int(max_size[1])), Image.Resampling.LANCZOS)
    if img.mode != "RGBA":
        img = img.convert("RGBA")
    return img


def _rgba_to_qpixmap(img: Image.Image) -> QPixmap:
    data = img.tobytes("raw", "RGBA")
    qimg = QImage(data, img.width, img.height, img.width * 4, QImage.Format.Format_RGBA8888).copy()
    return QPixmap.fromImage(qimg)


# 预览缩略图 LRU 缓存：避免重复解码同一张图片，同时按张数与总像素限制内存占用
_PREVIEW_CACHE: "OrderedDict[tuple[Any, ...], tuple[QPixmap, Image.Image]]" = OrderedDict()
_PREVIEW_CACHE_MAX_ENTRIES = 32
_PREVIEW_CACHE_MAX_PIXELS = 36_000_000


def _cache_put_preview(key: tuple[Any, ...], value: tuple[QPixmap, Image.Image]) -> None:
    _PREVIEW_CACHE[key] = value
    _PREVIEW_CACHE.move_to_end(key)
    while len(_PREVIEW_CACHE) > _PREVIEW_CACHE_MAX_ENTRIES or (
        len(_PREVIEW_CACHE) > 1
        and sum(pixmap.width() * pixmap.height() for pixmap, _img in _PREVIEW_CACHE.values()) > _PREVIEW_CACHE_MAX_PIXELS
    ):
        _PREVIEW_CACHE.popitem(last=False)


def clear_preview_cache() -> None:
    _PREVIEW_CACHE.clear()


def load_preview(image_source: Any, max_size: tuple[int, int] = (1400, 1400)) -> tuple[QPixmap, Image.Image]:
    """加载预览图并返回 `(缩略 QPixmap, 缩略 PIL 图像)`；文件来源带 LRU 缓存和 JPEG 快速降采样。"""
    max_w, max_h = int(max_size[0]), int(max_size[1])
    if isinstance(image_source, Image.Image):
        thumb = _downscaled_rgba(image_source, (max_w, max_h), copy_first=True)
        return _rgba_to_qpixmap(thumb), thumb
    if isinstance(image_source, (bytes, bytearray)):
        with Image.open(io.BytesIO(image_source)) as im:
            im.load()
            thumb = _downscaled_rgba(im, (max_w, max_h), copy_first=True)
        return _rgba_to_qpixmap(thumb), thumb
    path = Path(str(image_source)).expanduser()
    stat = path.stat()
    key = ("path", str(path.resolve()), stat.st_mtime_ns, stat.st_size, max_w, max_h)
    cached = _PREVIEW_CACHE.get(key)
    if cached is not None:
        _PREVIEW_CACHE.move_to_end(key)
        return cached
    with Image.open(path) as im:
        if im.format in ("JPEG", "MPO", "WEBP"):
            try:
                im.draft("RGB", (max_w, max_h))
            except Exception:  # noqa: BLE001
                pass
        im.load()
        thumb = _downscaled_rgba(im, (max_w, max_h), copy_first=False)
    value = (_rgba_to_qpixmap(thumb), thumb)
    _cache_put_preview(key, value)
    return value


# ---------------------------------------------------------------------------- 主题
LIGHT_PALETTE = {
    # 浅色主题：中性浅灰底 + 白色卡片，搭配克制的雾蓝强调色与柔和选中态。
    "bg": "#F6F7F9", "card": "#FFFFFF", "border": "#E6E8EC", "border_strong": "#CFD4DC",
    "input": "#FFFFFF", "header": "#F6F7F9",
    "text": "#1D2126", "muted": "#68707C", "hint": "#959DA8",
    "accent": "#3F6C9E", "accent_hover": "#335A86", "accent_soft": "#EAF1F8",
    "on_accent": "#FFFFFF",
    "success": "#2F7A55", "warning": "#9A6518", "error": "#B44A3F",
    "success_soft": "#EAF4EE", "warning_soft": "#FAF2E4", "error_soft": "#FBECEA",
    "sidebar": "#F6F7F9", "sidebar_top": "#F6F7F9", "sidebar_border": "#E6E8EC",
    "sidebar_text": "#1D2126", "sidebar_muted": "#858D99",
    "sidebar_group": "#9AA1AC", "sidebar_footer": "#F0F2F5",
    "sidebar_hover_text": "#1D2126", "sidebar_selected_text": "#1D2126",
    "sidebar_active": "#E2E7EE", "sidebar_hover": "#ECEFF3",
    "sidebar_selected_from": "#E7EEF7", "sidebar_selected_to": "#E0E9F4",
    "sidebar_selected_hover_from": "#DFE8F4", "sidebar_selected_hover_to": "#D4E0EE",
    "sidebar_selected_border": "#7FA3C7",
    "nav_icon": "#626A76", "nav_icon_active": "#1D2126",
    "theme_icon": "#68707C", "settings_icon": "#3F6C9E",
    "tree_alt": "#FBFCFD", "selection": "#E6EEF7", "selection_text": "#1F3A56",
    "row_hover": "#F2F5F9",
    "scrollbar": "#D2D6DD", "scrollbar_hover": "#B8BFC9",
    "nav_scrollbar": "#C9CED7", "nav_scrollbar_hover": "#AEB6C2",
}

DARK_PALETTE = {
    "bg": "#12161D", "card": "#1A2028", "border": "#2B3441", "border_strong": "#3D4958",
    "input": "#141A21", "header": "#12161D",
    "text": "#ECF0F4", "muted": "#A3AFBC", "hint": "#808D9B",
    "accent": "#86A8CF", "accent_hover": "#9CBADB", "accent_soft": "#273646",
    "on_accent": "#12161D",
    "success": "#5DB893", "warning": "#D6A264", "error": "#DC8178",
    "success_soft": "#1B3229", "warning_soft": "#352A1B", "error_soft": "#382322",
    "sidebar": "#141A21", "sidebar_top": "#1D2530", "sidebar_border": "#2E3946",
    "sidebar_text": "#F2F5F8", "sidebar_muted": "#8F9BA9",
    "sidebar_group": "#7F92B0", "sidebar_footer": "#222C38",
    "sidebar_hover_text": "#FFFFFF", "sidebar_selected_text": "#FFFFFF",
    "nav_icon": "#93A6C4", "nav_icon_active": "#FFFFFF",
    "theme_icon": "#A9BBD6", "settings_icon": "#86A8CF",
    "sidebar_active": "#2D3A49", "sidebar_hover": "#222C38",
    "sidebar_selected_from": "#3D566F", "sidebar_selected_to": "#32485F",
    "sidebar_selected_hover_from": "#47617C", "sidebar_selected_hover_to": "#3B526A",
    "sidebar_selected_border": "#7D9BB8",
    "tree_alt": "#171D25", "selection": "#34495F", "selection_text": "#F4F7FA",
    "row_hover": "#202934",
    "scrollbar": "#465364", "scrollbar_hover": "#5A697C",
    "nav_scrollbar": "#364352", "nav_scrollbar_hover": "#465669",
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
        # 将应用主题同步到系统窗口外观（macOS 原生标题栏 / 窗口控件随浅色、深色主题切换）。
        try:
            hints = QGuiApplication.styleHints()
            scheme = Qt.ColorScheme.Dark if self.name == "dark" else Qt.ColorScheme.Light
            if hints.colorScheme() != scheme:
                hints.setColorScheme(scheme)
        except Exception:  # noqa: BLE001
            pass
        assets = ASSETS_DIR.resolve().as_posix()
        chev_suffix = "dark" if self.name == "dark" else "light"
        chev_down = f"{assets}/chevron_{chev_suffix}.png"
        chev_up = f"{assets}/chevron_up_{chev_suffix}.png"
        qss = f"""
        QWidget {{ background: {pal['bg']}; color: {pal['text']}; font-size: 13px; }}
        QMainWindow, QDialog {{ background: {pal['bg']}; }}
        QFrame#card, QFrame#resultCard {{ background: {pal['card']}; border: 1px solid {pal['border']}; border-radius: 14px; }}
        QFrame#cardAccent {{ background: {pal['accent']}; border: none; border-radius: 2px; }}
        QFrame#appHeader {{ background: {pal['header']}; border: none; border-bottom: 1px solid {pal['border']}; }}
        QWidget#appStatusBar {{ background: {pal['header']}; border-top: 1px solid {pal['border']}; }}
        QFrame#currentImageChip {{ background: {pal['bg']}; border: 1px solid {pal['border']}; border-radius: 11px; }}
        QFrame#currentImageChip:hover {{ border-color: {pal['accent']}; background: {pal['accent_soft']}; }}
        QFrame#sidebar {{ background: qlineargradient(x1:0, y1:0, x2:0, y2:1, stop:0 {pal['sidebar_top']}, stop:1 {pal['sidebar']});
                           border: none; border-right: 1px solid {pal['sidebar_border']}; }}
        QSplitter#appSplitter {{ background: transparent; border: none; }}
        QSplitter#appSplitter::handle {{ background: transparent; }}
        QSplitter#appSplitter::handle:hover {{ background: {pal['sidebar_selected_border']}; }}
        QScrollArea#navScroll, QScrollArea#navScroll > QWidget, QWidget#navContainer, QWidget#navGroup {{ background: transparent; border: none; }}
        QStackedWidget#recoveryHolder, QStackedWidget#recoveryHolder > QWidget {{ background: transparent; border: none; }}
        QFrame#sidebarFooter {{ background: {pal['sidebar_footer']}; border: 1px solid {pal['sidebar_border']}; border-radius: 12px; }}
        QFrame#changelogSeparator {{ background: {pal['border']}; border: none; min-height: 1px; max-height: 1px; }}
        QLabel {{ background: transparent; }}
        QLabel#title {{ font-size: 23px; font-weight: 700; color: {pal['text']}; }}
        QLabel#subtitle {{ font-size: 12px; color: {pal['muted']}; }}
        QLabel#section {{ font-size: 14px; font-weight: 700; color: {pal['text']}; }}
        QLabel#muted {{ color: {pal['muted']}; font-size: 12px; }}
        QLabel#hint {{ color: {pal['hint']}; font-size: 12px; }}
        QLabel#error {{ color: {pal['error']}; font-size: 12px; }}
        QLabel#success {{ color: {pal['success']}; font-size: 12px; }}
        QLabel#warning {{ color: {pal['warning']}; font-size: 12px; }}
        QLabel#groupBadge {{ background: {pal['accent_soft']}; color: {pal['accent']}; border-radius: 7px;
                            padding: 3px 9px; font-size: 11px; font-weight: 700; }}
        QLabel#statusBadge {{ background: {pal['accent_soft']}; color: {pal['accent']}; border-radius: 12px;
                             padding: 5px 12px; font-size: 12px; font-weight: 600; }}
        QLabel#statusBadge[state="success"] {{ background: {pal['success_soft']}; color: {pal['success']}; }}
        QLabel#statusBadge[state="warning"] {{ background: {pal['warning_soft']}; color: {pal['warning']}; }}
        QLabel#statusBadge[state="error"] {{ background: {pal['error_soft']}; color: {pal['error']}; }}
        QLabel#chipThumb {{ background: {pal['card']}; border: 1px solid {pal['border']}; border-radius: 8px; }}
        QLabel#sidebarTitle {{ color: {pal['sidebar_text']}; font-size: 18px; font-weight: 700; }}
        QLabel#sidebarSub {{ color: {pal['sidebar_muted']}; font-size: 11px; }}
        QLabel#sidebarMuted {{ color: {pal['sidebar_muted']}; font-size: 11px; }}
        QPushButton#sidebarGroupButton {{ background: transparent; border: 1px solid transparent; border-radius: 8px; padding: 0; min-height: 28px; }}
        QPushButton#sidebarGroupButton:hover {{ background: {pal['sidebar_hover']}; border-color: {pal['sidebar_border']}; }}
        QPushButton#sidebarGroupButton:pressed {{ background: {pal['sidebar_active']}; }}
        QPushButton#sidebarGroupButton:focus {{ border-color: {pal['accent']}; }}
        QLabel#sidebarGroupText {{ color: {pal['sidebar_group']}; font-size: 11px; font-weight: 700; }}
        QLabel#sidebarGroupArrow {{ color: {pal['sidebar_group']}; font-size: 11px; font-weight: 700; }}
        QWidget#navGroupBody {{ background: transparent; border: none; }}
        QPushButton {{ background: {pal['input']}; color: {pal['text']}; border: 1px solid {pal['border']};
                       border-radius: 9px; padding: 7px 14px; min-height: 18px; font-weight: 500; }}
        QPushButton:hover {{ border-color: {pal['accent']}; background: {pal['accent_soft']}; }}
        QPushButton:pressed {{ background: {pal['selection']}; }}
        QPushButton:focus {{ border: 1px solid {pal['accent']}; }}
        QPushButton:disabled {{ color: {pal['hint']}; background: {pal['bg']}; border-color: {pal['border']}; }}
        QPushButton#primary {{ background: qlineargradient(x1:0, y1:0, x2:0, y2:1, stop:0 {pal['accent_hover']}, stop:1 {pal['accent']});
                              color: {pal['on_accent']}; border: none; font-weight: 700; padding: 9px 18px; }}
        QPushButton#primary:hover {{ background: {pal['accent_hover']}; }}
        QPushButton#primary:pressed {{ background: {pal['accent']}; }}
        QPushButton#primary:disabled {{ background: {pal['border']}; color: {pal['hint']}; }}
        QPushButton#ghost {{ background: transparent; border: 1px solid transparent; color: {pal['accent']}; padding: 5px 9px; }}
        QPushButton#ghost:hover {{ background: {pal['accent_soft']}; }}
        QPushButton#sidebarButton {{ background: transparent; color: {pal['sidebar_text']}; border: none;
                                     border-left: 4px solid transparent; text-align: left;
                                     padding: 9px 12px 9px 9px; border-radius: 10px; font-size: 13px; font-weight: 500; }}
        QPushButton#sidebarButton:hover {{ background: {pal['sidebar_hover']}; color: {pal['sidebar_hover_text']}; }}
        QPushButton#sidebarButton:pressed {{ background: {pal['sidebar_active']}; }}
        QPushButton#sidebarButton:checked {{ background: qlineargradient(x1:0, y1:0, x2:1, y2:1,
                                             stop:0 {pal['sidebar_selected_from']}, stop:1 {pal['sidebar_selected_to']});
                                             color: {pal['sidebar_selected_text']}; border-left: 4px solid {pal['sidebar_selected_border']}; font-weight: 700; }}
        QPushButton#sidebarButton:checked:hover {{ background: qlineargradient(x1:0, y1:0, x2:1, y2:1,
                                             stop:0 {pal['sidebar_selected_hover_from']}, stop:1 {pal['sidebar_selected_hover_to']}); color: {pal['sidebar_selected_text']}; }}
        QPushButton#sidebarButton:checked:pressed {{ background: {pal['sidebar_selected_to']}; color: {pal['sidebar_selected_text']}; }}
        QPushButton#sidebarLink {{ background: transparent; color: {pal['sidebar_muted']}; border: 1px solid transparent;
                                   text-align: left; padding: 7px 8px; border-radius: 8px; }}
        QPushButton#sidebarLink:hover {{ color: {pal['sidebar_text']}; background: {pal['sidebar_hover']}; }}
        QPushButton#sidebarToggle {{ background: transparent; border: 1px solid transparent; border-radius: 8px; padding: 0; }}
        QPushButton#sidebarToggle:hover {{ background: {pal['sidebar_hover']}; border-color: {pal['sidebar_border']}; }}
        QPushButton#sidebarToggle:pressed {{ background: {pal['sidebar_active']}; }}
        QLineEdit, QComboBox, QSpinBox, QDoubleSpinBox {{ background: {pal['input']}; color: {pal['text']};
            border: 1px solid {pal['border']}; border-radius: 9px; padding: 7px 10px; }}
        QLineEdit, QSpinBox, QDoubleSpinBox {{ selection-background-color: {pal['accent']}; selection-color: {pal['on_accent']}; }}
        QComboBox {{ selection-background-color: {pal['selection']}; selection-color: {pal['selection_text']}; }}
        QLineEdit:hover, QComboBox:hover, QSpinBox:hover, QDoubleSpinBox:hover {{ border-color: {pal['border_strong']}; }}
        QLineEdit:focus, QComboBox:focus, QSpinBox:focus, QDoubleSpinBox:focus {{ border: 1px solid {pal['accent']}; }}
        QLineEdit#dropTarget[dragActive="true"] {{ border: 2px dashed {pal['accent']}; background: {pal['accent_soft']}; }}
        QLineEdit:disabled, QComboBox:disabled, QSpinBox:disabled, QDoubleSpinBox:disabled {{ color: {pal['hint']}; background: {pal['bg']}; }}
        QComboBox::drop-down {{ border: none; width: 24px; }}
        QComboBox::down-arrow {{ image: url("{chev_down}"); width: 11px; height: 11px; }}
        QSpinBox::up-button, QDoubleSpinBox::up-button {{ subcontrol-origin: border; subcontrol-position: top right;
            width: 20px; margin: 3px 3px 0 0; border: none; background: transparent; }}
        QSpinBox::down-button, QDoubleSpinBox::down-button {{ subcontrol-origin: border; subcontrol-position: bottom right;
            width: 20px; margin: 0 3px 3px 0; border: none; background: transparent; }}
        QSpinBox::up-button:hover, QDoubleSpinBox::up-button:hover,
        QSpinBox::down-button:hover, QDoubleSpinBox::down-button:hover {{ background: {pal['accent_soft']}; border-radius: 4px; }}
        QSpinBox::up-arrow, QDoubleSpinBox::up-arrow {{ image: url("{chev_up}"); width: 9px; height: 9px; }}
        QSpinBox::down-arrow, QDoubleSpinBox::down-arrow {{ image: url("{chev_down}"); width: 9px; height: 9px; }}
        QPlainTextEdit, QTextEdit {{ background: {pal['input']}; color: {pal['text']}; border: 1px solid {pal['border']};
            border-radius: 10px; padding: 9px; selection-background-color: {pal['accent']}; selection-color: {pal['on_accent']}; }}
        QPlainTextEdit:focus, QTextEdit:focus {{ border: 1px solid {pal['accent']}; }}
        QPlainTextEdit#code {{ font-family: Menlo, Consolas, monospace; font-size: 12px; }}
        QPlainTextEdit#log {{ font-family: Menlo, Consolas, monospace; font-size: 12px; }}
        QComboBox QAbstractItemView {{ background: {pal['card']}; color: {pal['text']}; border: 1px solid {pal['border']};
            border-radius: 8px; padding: 4px; outline: 0; selection-background-color: {pal['selection']}; selection-color: {pal['selection_text']}; }}
        QComboBox QAbstractItemView::item {{ padding: 2px 5px; min-height: 18px; }}
        QCheckBox, QRadioButton {{ spacing: 8px; background: transparent; padding: 1px 0; }}
        QCheckBox::indicator, QRadioButton::indicator {{ width: 18px; height: 18px; border: none; background: transparent; }}
        QCheckBox::indicator {{ image: url("{assets}/checkbox_off.png"); }}
        QCheckBox::indicator:hover {{ image: url("{assets}/checkbox_off_hover.png"); }}
        QCheckBox::indicator:checked {{ image: url("{assets}/checkbox_on.png"); }}
        QCheckBox::indicator:checked:hover {{ image: url("{assets}/checkbox_on_hover.png"); }}
        QCheckBox::indicator:disabled {{ image: url("{assets}/checkbox_off_disabled.png"); }}
        QCheckBox::indicator:checked:disabled {{ image: url("{assets}/checkbox_on_disabled.png"); }}
        QRadioButton::indicator {{ image: url("{assets}/radio_off.png"); }}
        QRadioButton::indicator:hover {{ image: url("{assets}/radio_off_hover.png"); }}
        QRadioButton::indicator:checked {{ image: url("{assets}/radio_on.png"); }}
        QRadioButton::indicator:checked:hover {{ image: url("{assets}/radio_on_hover.png"); }}
        QRadioButton::indicator:disabled {{ image: url("{assets}/radio_off_disabled.png"); }}
        QRadioButton::indicator:checked:disabled {{ image: url("{assets}/radio_on_disabled.png"); }}
        QSlider::groove:horizontal {{ height: 6px; background: {pal['border']}; border-radius: 3px; }}
        QSlider::sub-page:horizontal {{ background: {pal['accent']}; border-radius: 3px; }}
        QSlider::handle:horizontal {{ width: 16px; height: 16px; margin: -5px 0; border-radius: 8px;
            background: #FFFFFF; border: 2px solid {pal['accent']}; }}
        QSlider::handle:horizontal:hover {{ border-color: {pal['accent_hover']}; background: {pal['accent_soft']}; }}
        QSlider::sub-page:horizontal:disabled {{ background: {pal['border_strong']}; }}
        QSlider::handle:horizontal:disabled {{ border-color: {pal['border_strong']}; background: {pal['bg']}; }}
        QGroupBox {{ border: 1px solid {pal['border']}; border-radius: 12px; margin-top: 12px; padding: 12px 10px 10px 10px;
            background: {pal['card']}; font-weight: 600; }}
        QGroupBox::title {{ subcontrol-origin: margin; left: 12px; padding: 0 4px; color: {pal['muted']}; }}
        QTabWidget::pane {{ border: 1px solid {pal['border']}; border-radius: 10px; background: {pal['card']}; }}
        QTabBar::tab {{ background: transparent; color: {pal['muted']}; padding: 8px 16px; border-radius: 8px 8px 0 0;
                        margin-right: 2px; border-bottom: 2px solid transparent; }}
        QTabBar::tab:hover {{ color: {pal['text']}; background: {pal['accent_soft']}; }}
        QTabBar::tab:selected {{ color: {pal['accent']}; background: {pal['accent_soft']}; border-bottom: 2px solid {pal['accent']}; font-weight: 700; }}
        QTableWidget, QTreeWidget, QListWidget {{ background: {pal['card']}; alternate-background-color: {pal['tree_alt']};
            border: 1px solid {pal['border']}; border-radius: 10px; gridline-color: {pal['border']}; outline: 0;
            selection-background-color: {pal['selection']}; selection-color: {pal['selection_text']}; }}
        QTableWidget::item, QTreeWidget::item {{ padding: 5px 6px; }}
        QListWidget::item {{ padding: 4px 6px; border-left: 3px solid transparent; }}
        QTableWidget::item:hover, QTreeWidget::item:hover, QListWidget::item:hover {{ background: {pal['row_hover']}; }}
        QTableWidget::item:selected, QTreeWidget::item:selected {{
            background: {pal['selection']}; color: {pal['selection_text']}; }}
        QListWidget::item:selected {{ background: {pal['selection']}; color: {pal['selection_text']};
                                      border-left: 3px solid {pal['accent']}; }}
        QHeaderView::section {{ background: {pal['bg']}; color: {pal['muted']}; padding: 7px 6px; border: none;
            border-bottom: 1px solid {pal['border']}; font-weight: 600; }}
        QProgressBar {{ background: {pal['bg']}; border: 1px solid {pal['border']}; border-radius: 6px; text-align: center;
            height: 10px; color: transparent; }}
        QProgressBar::chunk {{ background: qlineargradient(x1:0, y1:0, x2:1, y2:0, stop:0 {pal['accent']}, stop:1 {pal['accent_hover']});
                               border-radius: 5px; }}
        QScrollArea {{ border: none; background: transparent; }}
        QScrollBar:vertical {{ background: transparent; width: 8px; margin: 0; }}
        QScrollBar::handle:vertical {{ background: {pal['scrollbar']}; border-radius: 4px; min-height: 24px; }}
        QScrollBar::handle:vertical:hover {{ background: {pal['scrollbar_hover']}; }}
        QScrollBar:horizontal {{ background: transparent; height: 8px; margin: 0; }}
        QScrollBar::handle:horizontal {{ background: {pal['scrollbar']}; border-radius: 4px; min-width: 24px; }}
        QScrollBar::handle:horizontal:hover {{ background: {pal['scrollbar_hover']}; }}
        QScrollBar::add-line, QScrollBar::sub-line {{ height: 0; width: 0; }}
        QScrollArea#navScroll QScrollBar:vertical {{ background: transparent; width: 6px; margin: 2px 0; }}
        QScrollArea#navScroll QScrollBar::handle:vertical {{ background: {pal['nav_scrollbar']}; border-radius: 3px; min-height: 28px; }}
        QScrollArea#navScroll QScrollBar::handle:vertical:hover {{ background: {pal['nav_scrollbar_hover']}; }}
        QScrollArea#navScroll QScrollBar::add-line:vertical, QScrollArea#navScroll QScrollBar::sub-line:vertical {{ height: 0; }}
        QSplitter::handle {{ background: {pal['border']}; }}
        QToolTip {{ background: {pal['sidebar']}; color: {pal['sidebar_text']}; border: 1px solid {pal['sidebar_border']};
                    border-radius: 7px; padding: 6px 8px; }}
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
        palette.setColor(QPalette.ColorRole.Highlight, QColor(pal["selection"]))
        palette.setColor(QPalette.ColorRole.HighlightedText, QColor(pal["selection_text"]))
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

    def toast(self, message: str, kind: str = "info", action_text: str = "",
              action: Optional[Callable[[], Any]] = None) -> None:
        self.app.toast(message, kind, action_text=action_text, action=action)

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

    def on_settings_reset(self) -> None:
        """所有设置恢复默认值后刷新本页控件（默认无操作）。"""


class Card(QFrame):
    """带标题的圆角卡片容器。"""

    def __init__(self, title: str = "", parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setObjectName("card")
        self.outer = QVBoxLayout(self)
        self.outer.setContentsMargins(16, 14, 16, 14)
        self.outer.setSpacing(10)
        self.title_label: Optional[QLabel] = None
        if title:
            header = QHBoxLayout()
            header.setContentsMargins(0, 0, 0, 0)
            header.setSpacing(8)
            accent = QFrame()
            accent.setObjectName("cardAccent")
            accent.setFixedSize(4, 16)
            self.title_label = QLabel(title)
            self.title_label.setObjectName("section")
            self.title_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
            header.addWidget(accent)
            header.addWidget(self.title_label, 1)
            self.outer.addLayout(header)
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
                 placeholder: str = "", accept_drops: bool = False,
                 drop_kind: str = "image") -> None:
        super().__init__(parent)
        self.mode = mode
        self.filetypes = filetypes or [("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic"),
                                       ("所有文件", "*")]
        self.on_change = on_change
        self._last_path = ""
        self._accept_drops = bool(accept_drops)
        self._drop_kind = str(drop_kind or "image")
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
        self.edit.setClearButtonEnabled(True)
        self.edit.setToolTip("点击输入框右侧 × 可清空路径并清除对应预览")
        self.edit.textChanged.connect(self._on_text_changed)
        self.edit.editingFinished.connect(self._on_focus_out)
        if self._accept_drops:
            # 拖拽由 PathPicker 统一接收，避免 QLineEdit 默认文本拖放吞掉文件。
            self.edit.setAcceptDrops(False)
            self.edit.setObjectName("dropTarget")
            self.edit.setProperty("dragActive", False)
            self.setAcceptDrops(True)
            self.setToolTip("可直接把文件拖拽到此输入框或“浏览…”按钮上")
            self.edit.setToolTip("可直接拖拽文件到此处；点击右侧 × 可清空路径并清除对应预览")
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

    # ------------------------------------------------------------------ 拖拽
    def _drop_paths_from_mime(self, mime: Any) -> list[str]:
        if not self._accept_drops or mime is None:
            return []
        raw: list[str] = []
        if mime.hasUrls():
            raw.extend(url.toLocalFile() for url in mime.urls() if url.isLocalFile())
        elif mime.hasText():
            raw.extend(parse_drop_paths(self, mime.text()))
        result: list[str] = []
        for item in raw:
            if not item:
                continue
            try:
                target = Path(str(item)).expanduser()
            except OSError:
                continue
            if self._drop_kind == "image":
                ok = target.is_file() and is_image_path(target)
            elif self._drop_kind == "dir":
                ok = target.is_dir()
            else:
                ok = target.is_file()
            if ok:
                result.append(str(target))
        return result

    def _set_drag_active(self, active: bool) -> None:
        if not self._accept_drops:
            return
        active = bool(active)
        if bool(self.edit.property("dragActive")) == active:
            return
        self.edit.setProperty("dragActive", active)
        style = self.edit.style()
        if style is not None:
            style.unpolish(self.edit)
            style.polish(self.edit)
        self.edit.update()

    def dragEnterEvent(self, event) -> None:  # noqa: N802
        if self._drop_paths_from_mime(event.mimeData()):
            self._set_drag_active(True)
            event.acceptProposedAction()
        else:
            event.ignore()

    def dragMoveEvent(self, event) -> None:  # noqa: N802
        if self._drop_paths_from_mime(event.mimeData()):
            event.acceptProposedAction()
        else:
            event.ignore()

    def dragLeaveEvent(self, event) -> None:  # noqa: N802
        self._set_drag_active(False)
        super().dragLeaveEvent(event)

    def dropEvent(self, event) -> None:  # noqa: N802
        paths = self._drop_paths_from_mime(event.mimeData())
        self._set_drag_active(False)
        if paths:
            self.set(paths[0])
            event.acceptProposedAction()
        else:
            event.ignore()

    def get(self) -> str:
        return self.edit.text().strip()

    def clear(self) -> None:
        """清空路径与错误提示，并触发 pathChanged("")。"""
        self.set("")
        self.clear_error()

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


class CurrentImageChip(QFrame):
    """顶部“当前图片”缩略图卡片：显示小图，点击可打开大图查看器。"""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setObjectName("currentImageChip")
        self.setAttribute(Qt.WidgetAttribute.WA_Hover, True)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self._path = ""
        layout = QHBoxLayout(self)
        layout.setContentsMargins(6, 4, 10, 4)
        layout.setSpacing(8)
        self.thumb_label = QLabel()
        self.thumb_label.setObjectName("chipThumb")
        self.thumb_label.setFixedSize(38, 38)
        self.thumb_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.thumb_label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.label = QLabel("当前图片：（未选择）")
        self.label.setObjectName("muted")
        self.label.setMinimumWidth(118)
        self.label.setMaximumWidth(188)
        self.label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.thumb_label)
        layout.addWidget(self.label)
        self._set_placeholder()

    def _set_placeholder(self) -> None:
        pixmap = asset_pixmap("chip_placeholder.png", 32, 32)
        if pixmap.isNull():
            self.thumb_label.setText("图")
        else:
            self.thumb_label.setPixmap(pixmap)

    def set_image(self, path: str) -> None:
        self._path = str(path or "")
        if not self._path:
            self.label.setText("当前图片：（未选择）")
            self.setToolTip("")
            self._set_placeholder()
            return
        target = Path(self._path)
        name = target.name or self._path
        short = name if len(name) <= 20 else name[:10] + "…" + name[-9:]
        self.label.setText(f"当前图片：{short}")
        self.setToolTip(f"{self._path}\n点击查看大图")
        try:
            pixmap, _img = load_preview(self._path, max_size=(96, 96))
            if pixmap.isNull():
                self._set_placeholder()
            else:
                self.thumb_label.setPixmap(pixmap.scaled(
                    34, 34, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation))
        except Exception:  # noqa: BLE001
            self._set_placeholder()

    def viewer_data(self) -> tuple[list[str], int, list[str]]:
        if self._path and Path(self._path).is_file():
            return [self._path], 0, [Path(self._path).name or self._path]
        return [], 0, []

    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton and self.viewer_data()[0]:
            images, index, titles = self.viewer_data()
            ImageViewerDialog(images, index, titles=titles, parent=self.window(),
                              config=getattr(self.window(), "config", None)).exec()
            event.accept()
            return
        super().mousePressEvent(event)


VIEWER_MIN_WIDTH = 760
VIEWER_MIN_HEIGHT = 560
VIEWER_SIZE_PRESETS = (
    ("自适应（按屏幕）", 0, 0),
    ("900 × 640", 900, 640),
    ("1100 × 760", 1100, 760),
    ("1360 × 900", 1360, 900),
    ("1600 × 1000", 1600, 1000),
    ("自定义", None, None),
)


class ImageViewerDialog(QDialog):
    """大图查看对话框：支持键盘切换、窗口尺寸自定义并持久化、底部缩略图显隐。"""

    def __init__(self, images: Iterable[Any], index: int = 0,
                 titles: Optional[Iterable[str]] = None,
                 on_index_changed: Optional[Callable[[int], None]] = None,
                 parent: Optional[QWidget] = None,
                 config: Optional[Any] = None,
                 data_provider: Optional[Callable[[], tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]]] = None) -> None:
        super().__init__(parent)
        self._images = list(images)
        self._titles = list(titles or [])
        self._on_index_changed = on_index_changed
        self._data_provider = data_provider
        self._last_gallery_sig: tuple[Any, ...] = self._gallery_signature()
        self._provider_refreshing = False
        self._cache: dict[int, QPixmap] = {}
        self._pixmap: Optional[QPixmap] = None
        self._zoom: Optional[float] = None
        self._fit_scale = 1.0
        self._panning = False
        self._pan_start_global = None
        self._pan_start_h = 0
        self._pan_start_v = 0
        self._thumb_items: list[QListWidgetItem] = []
        self.current_index = 0
        # ---- 读取持久化偏好
        if config is None:
            try:
                from .config import get_active_config
                config = get_active_config()
            except Exception:  # noqa: BLE001
                config = None
        self._config = config
        prefs: dict[str, Any] = {}
        if config is not None:
            try:
                prefs = config.section("viewer") or {}
            except Exception:  # noqa: BLE001
                prefs = {}
        try:
            saved_w = int(prefs.get("width", 0) or 0)
            saved_h = int(prefs.get("height", 0) or 0)
        except Exception:  # noqa: BLE001
            saved_w, saved_h = 0, 0
        self._saved_size = (saved_w, saved_h)
        self._adaptive_mode = saved_w <= 0 or saved_h <= 0
        self._show_thumbs = bool(prefs.get("show_thumbs", True))
        self._syncing_size = False
        self._applying_size = False
        self._ready_for_user_resize = False
        self._thumbs_guard = False

        self.setWindowTitle("图片查看")
        self.setModal(True)
        self.setSizeGripEnabled(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setMinimumSize(VIEWER_MIN_WIDTH, VIEWER_MIN_HEIGHT)
        assets = ASSETS_DIR.resolve().as_posix()
        self.setStyleSheet(
            "QDialog { background: #0A0F18; }"
            "QLabel { color: #E8EEF8; }"
            "QLabel#viewerTitle { color: #F4F8FF; font-size: 16px; font-weight: 700; }"
            "QLabel#viewerCounter { color: #C5D5EE; background: #151F2F; border: 1px solid #26364F;"
            " border-radius: 12px; padding: 4px 11px; font-weight: 600; }"
            "QLabel#viewerHint { color: #8FA2BF; font-size: 12px; }"
            "QPushButton { color: #EAF1FF; background: #1C293C; border: 1px solid #334763;"
            " border-radius: 9px; padding: 7px 15px; font-weight: 600; }"
            "QPushButton:hover { background: #283A55; border-color: #5B8DEF; }"
            "QPushButton:pressed { background: #162235; }"
            "QPushButton:checked { background: #22385A; border-color: #5B8DEF; }"
            "QPushButton:disabled { color: #5C6C84; background: #121B29; border-color: #1F2C40; }"
            "QComboBox, QSpinBox { color: #EAF1FF; background: #121B29; border: 1px solid #2A3D57;"
            " border-radius: 8px; padding: 5px 8px; min-height: 18px; }"
            "QComboBox:hover, QSpinBox:hover { border-color: #5B8DEF; }"
            "QComboBox:focus, QSpinBox:focus { border-color: #5B8DEF; }"
            "QComboBox QAbstractItemView { background: #141F30; color: #EAF1FF; border: 1px solid #2A3D57;"
            " selection-background-color: #24406A; selection-color: #FFFFFF; outline: 0; }"
            "QComboBox::drop-down { border: none; width: 20px; }"
            f'QComboBox::down-arrow {{ image: url("{assets}/chevron_dark.png"); width: 10px; height: 10px; }}'
            "QSpinBox::up-button, QSpinBox::down-button { width: 16px; border: none; background: transparent; }"
            f'QSpinBox::up-arrow {{ image: url("{assets}/chevron_up_dark.png"); width: 8px; height: 8px; }}'
            f'QSpinBox::down-arrow {{ image: url("{assets}/chevron_dark.png"); width: 8px; height: 8px; }}'
            "QListWidget#viewerThumbs { background: #0E1623; border: 1px solid #223149; border-radius: 10px;"
            " padding: 4px; outline: 0; }"
            "QListWidget#viewerThumbs::item { border: 2px solid transparent; border-radius: 8px; padding: 2px;"
            " margin: 2px; background: #121D2E; }"
            "QListWidget#viewerThumbs::item:hover { background: #18263B; border-color: #334B6D; }"
            "QListWidget#viewerThumbs::item:selected { background: #1D2D4A; border: 2px solid #5B8DEF; }"
            "QScrollBar:vertical { background: #0E1623; width: 10px; margin: 0; }"
            "QScrollBar::handle:vertical { background: #334763; min-height: 30px; border-radius: 5px; }"
            "QScrollBar::handle:vertical:hover { background: #5B8DEF; }"
            "QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical { height: 0; background: transparent; }"
            "QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical { background: transparent; }"
            "QScrollBar:horizontal { background: #0E1623; height: 10px; margin: 0; }"
            "QScrollBar::handle:horizontal { background: #334763; min-width: 30px; border-radius: 5px; }"
            "QScrollBar::handle:horizontal:hover { background: #5B8DEF; }"
            "QScrollBar::add-line:horizontal, QScrollBar::sub-line:horizontal { width: 0; background: transparent; }"
            "QScrollBar::add-page:horizontal, QScrollBar::sub-page:horizontal { background: transparent; }"
        )
        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)
        top = QHBoxLayout()
        top.setContentsMargins(18, 12, 18, 4)
        top.setSpacing(10)
        self.title_label = QLabel("")
        self.title_label.setObjectName("viewerTitle")
        self.title_label.setMinimumWidth(120)
        self.title_label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self.counter_label = QLabel("")
        self.counter_label.setObjectName("viewerCounter")
        top.addWidget(self.title_label, 1)
        top.addWidget(self.counter_label)
        root.addLayout(top)
        # 第二行：键盘提示 + 窗口尺寸控制
        toolbar = QHBoxLayout()
        toolbar.setContentsMargins(18, 2, 18, 6)
        toolbar.setSpacing(8)
        self.hint_label = QLabel("")
        self.hint_label.setObjectName("viewerHint")
        self.hint_label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        toolbar.addWidget(self.hint_label, 1)
        size_label = QLabel("尺寸")
        size_label.setObjectName("viewerHint")
        toolbar.addWidget(size_label)
        self.size_combo = QComboBox()
        self.size_combo.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.size_combo.setFixedWidth(138)
        self.size_combo.setToolTip("大图查看器窗口尺寸，修改后自动记忆")
        for text, w, h in VIEWER_SIZE_PRESETS:
            data = QSize(w or 0, h or 0) if w is not None else None
            self.size_combo.addItem(text, data)
        toolbar.addWidget(self.size_combo)
        self.width_spin = QSpinBox()
        self.width_spin.setRange(VIEWER_MIN_WIDTH, 6000)
        self.width_spin.setKeyboardTracking(False)
        self.width_spin.setPrefix("宽 ")
        self.width_spin.setFixedWidth(92)
        self.width_spin.setToolTip("大图查看器宽度（像素）")
        toolbar.addWidget(self.width_spin)
        times_label = QLabel("×")
        times_label.setObjectName("viewerHint")
        toolbar.addWidget(times_label)
        self.height_spin = QSpinBox()
        self.height_spin.setRange(VIEWER_MIN_HEIGHT, 5000)
        self.height_spin.setKeyboardTracking(False)
        self.height_spin.setPrefix("高 ")
        self.height_spin.setFixedWidth(92)
        self.height_spin.setToolTip("大图查看器高度（像素）")
        toolbar.addWidget(self.height_spin)
        root.addLayout(toolbar)
        self.image_scroll = QScrollArea()
        self.image_scroll.setFrameShape(QFrame.Shape.NoFrame)
        self.image_scroll.setWidgetResizable(True)
        self.image_scroll.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.image_scroll.setStyleSheet(
            "QScrollArea { background: #0A0F18; border: none; }"
            "QScrollArea > QWidget > QWidget { background: #0A0F18; }"
        )
        self.image_label = QLabel("")
        self.image_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.image_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        self.image_label.setMinimumSize(1, 1)
        self.image_label.setStyleSheet("QLabel { color: #CBD5E1; font-size: 14px; background: #0A0F18; }")
        self.image_scroll.setWidget(self.image_label)
        self.image_scroll.viewport().installEventFilter(self)
        self.image_label.installEventFilter(self)
        root.addWidget(self.image_scroll, 1)

        thumb_holder = QWidget()
        thumb_layout = QHBoxLayout(thumb_holder)
        thumb_layout.setContentsMargins(18, 4, 18, 4)
        thumb_layout.setSpacing(0)
        self.thumb_list = QListWidget()
        self.thumb_list.setObjectName("viewerThumbs")
        self.thumb_list.setViewMode(QListView.ViewMode.IconMode)
        self.thumb_list.setFlow(QListView.Flow.LeftToRight)
        self.thumb_list.setMovement(QListView.Movement.Static)
        self.thumb_list.setWrapping(False)
        self.thumb_list.setIconSize(QSize(92, 60))
        self.thumb_list.setGridSize(QSize(108, 74))
        self.thumb_list.setFixedHeight(86)
        self.thumb_list.setSpacing(4)
        self.thumb_list.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
        self.thumb_list.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.thumb_list.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.thumb_list.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.thumb_list.itemClicked.connect(self._on_thumb_clicked)
        thumb_layout.addWidget(self.thumb_list, 1)
        root.addWidget(thumb_holder)
        self._thumb_holder = thumb_holder

        bottom = QHBoxLayout()
        bottom.setContentsMargins(18, 8, 18, 14)
        bottom.setSpacing(8)
        self.thumbs_button = QPushButton("隐藏缩略图")
        self.thumbs_button.setCheckable(True)
        self.thumbs_button.setChecked(self._show_thumbs)
        self.thumbs_button.setToolTip("显示/隐藏底部缩略图（快捷键 T）")
        self.thumbs_button.toggled.connect(self._on_thumbs_toggled)
        self.prev_button = QPushButton("← 上一张")
        self.next_button = QPushButton("下一张 →")
        self.save_button = QPushButton("保存图片…")
        self.close_button = QPushButton("关闭 (Esc)")
        self.save_button.setToolTip("把当前大图保存到本地（快捷键 S）")
        self.zoom_out_button = QPushButton("−")
        self.zoom_in_button = QPushButton("＋")
        self.zoom_fit_button = QPushButton("适应")
        self.zoom_actual_button = QPushButton("1:1")
        self.zoom_label = QLabel("适应")
        self.zoom_label.setObjectName("viewerHint")
        self.zoom_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.zoom_label.setFixedWidth(74)
        self.zoom_out_button.setFixedWidth(36)
        self.zoom_in_button.setFixedWidth(36)
        self.zoom_fit_button.setToolTip("适应窗口（快捷键 0）")
        self.zoom_actual_button.setToolTip("按 100% 原尺寸显示（快捷键 1）")
        self.zoom_out_button.setToolTip("缩小（快捷键 - 或滚轮向下）")
        self.zoom_in_button.setToolTip("放大（快捷键 + 或滚轮向上）")
        self.zoom_out_button.clicked.connect(self.zoom_out)
        self.zoom_in_button.clicked.connect(self.zoom_in)
        self.zoom_fit_button.clicked.connect(self.zoom_fit)
        self.zoom_actual_button.clicked.connect(self.zoom_actual)
        for button in (self.prev_button, self.next_button, self.save_button, self.close_button,
                       self.zoom_out_button, self.zoom_in_button, self.zoom_fit_button,
                       self.zoom_actual_button):
            button.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.prev_button.clicked.connect(lambda: self.step(-1))
        self.next_button.clicked.connect(lambda: self.step(1))
        self.save_button.clicked.connect(self._save_current_image)
        self.close_button.clicked.connect(self.accept)
        bottom.addWidget(self.thumbs_button)
        bottom.addStretch(1)
        bottom.addWidget(self.zoom_out_button)
        bottom.addWidget(self.zoom_label)
        bottom.addWidget(self.zoom_in_button)
        bottom.addWidget(self.zoom_fit_button)
        bottom.addWidget(self.zoom_actual_button)
        bottom.addWidget(self.save_button)
        bottom.addWidget(self.prev_button)
        bottom.addWidget(self.next_button)
        bottom.addWidget(self.close_button)
        root.addLayout(bottom)
        self._build_thumbnails()
        self._apply_initial_size()
        self.size_combo.currentIndexChanged.connect(self._on_preset_changed)
        self.width_spin.valueChanged.connect(self._on_size_spin_changed)
        self.height_spin.valueChanged.connect(self._on_size_spin_changed)
        self._refresh_timer = QTimer(self)
        self._refresh_timer.setInterval(300)
        self._refresh_timer.timeout.connect(self._refresh_from_provider)
        if self._data_provider is not None:
            self._refresh_timer.start()
        self.set_index(index, notify=False)
        self.setFocus()

    # ------------------------------------------------------------------ 尺寸与持久化
    def _screen_geo(self):
        screen = QGuiApplication.primaryScreen()
        return screen.availableGeometry() if screen is not None else None

    def _adaptive_size(self) -> QSize:
        geo = self._screen_geo()
        if geo is None:
            return QSize(1100, 760)
        width = min(max(VIEWER_MIN_WIDTH, int(geo.width() * 0.9)), max(VIEWER_MIN_WIDTH, geo.width() - 40))
        height = min(max(VIEWER_MIN_HEIGHT, int(geo.height() * 0.85)), max(VIEWER_MIN_HEIGHT, geo.height() - 60))
        return QSize(width, height)

    def _clamp_size(self, width: int, height: int) -> QSize:
        geo = self._screen_geo()
        max_w = geo.width() if geo is not None else 6000
        max_h = geo.height() if geo is not None else 5000
        w = max(VIEWER_MIN_WIDTH, min(int(width), max(VIEWER_MIN_WIDTH, max_w)))
        h = max(VIEWER_MIN_HEIGHT, min(int(height), max(VIEWER_MIN_HEIGHT, max_h)))
        return QSize(w, h)

    def _select_combo_for_size(self, width: int, height: int) -> None:
        if self._adaptive_mode:
            index = 0
        else:
            index = self.size_combo.count() - 1  # 自定义
            for i in range(self.size_combo.count() - 1):
                data = self.size_combo.itemData(i)
                if isinstance(data, QSize) and data.width() == width and data.height() == height:
                    index = i
                    break
        self.size_combo.blockSignals(True)
        self.size_combo.setCurrentIndex(index)
        self.size_combo.blockSignals(False)

    def _apply_initial_size(self) -> None:
        saved_w, saved_h = self._saved_size
        self._syncing_size = True
        if not self._adaptive_mode and saved_w > 0 and saved_h > 0:
            self.resize(self._clamp_size(saved_w, saved_h))
        else:
            self._adaptive_mode = True
            self.resize(self._adaptive_size())
        self.width_spin.setValue(self.width())
        self.height_spin.setValue(self.height())
        self._select_combo_for_size(self.width(), self.height())
        self._syncing_size = False

    def _apply_window_size(self, size: QSize) -> None:
        self._applying_size = True
        self.resize(size)
        self._applying_size = False
        self._syncing_size = True
        self.width_spin.setValue(self.width())
        self.height_spin.setValue(self.height())
        self._syncing_size = False
        self._render()

    def _on_preset_changed(self, index: int) -> None:
        if self._syncing_size:
            return
        data = self.size_combo.itemData(index)
        if data is None:
            return
        if isinstance(data, QSize) and data.width() > 0 and data.height() > 0:
            self._adaptive_mode = False
            size = self._clamp_size(data.width(), data.height())
        else:
            self._adaptive_mode = True
            size = self._adaptive_size()
        self._apply_window_size(size)
        self._select_combo_for_size(self.width(), self.height())

    def _on_size_spin_changed(self, _value: int) -> None:
        if self._syncing_size or self._applying_size:
            return
        self._adaptive_mode = False
        size = self._clamp_size(self.width_spin.value(), self.height_spin.value())
        self._apply_window_size(size)
        self._select_combo_for_size(self.width(), self.height())

    def _viewer_prefs(self) -> dict[str, Any]:
        width = 0 if self._adaptive_mode else int(self.width())
        height = 0 if self._adaptive_mode else int(self.height())
        return {"width": width, "height": height, "show_thumbs": bool(self._show_thumbs)}

    def _save_viewer_prefs(self) -> None:
        if self._config is None:
            return
        try:
            self._config.update_section("viewer", **self._viewer_prefs())
            self._config.save()
        except Exception:  # noqa: BLE001
            pass

    def done(self, result: int) -> None:  # noqa: D401
        self._refresh_timer.stop()
        self._save_viewer_prefs()
        super().done(result)

    def closeEvent(self, event) -> None:  # noqa: N802
        self._refresh_timer.stop()
        self._save_viewer_prefs()
        super().closeEvent(event)

    def _enable_user_resize(self) -> None:
        self._ready_for_user_resize = True
        self._sync_size_controls_from_window()

    def _sync_size_controls_from_window(self) -> None:
        if not hasattr(self, "width_spin"):
            return
        self._syncing_size = True
        self.width_spin.setValue(self.width())
        self.height_spin.setValue(self.height())
        self._select_combo_for_size(self.width(), self.height())
        self._syncing_size = False

    # ------------------------------------------------------------------ 缩略图显隐
    def _set_thumbs_visible(self, visible: bool, persist: bool = True) -> None:
        self._show_thumbs = bool(visible)
        self._thumbs_guard = True
        self.thumbs_button.setChecked(self._show_thumbs)
        self._thumbs_guard = False
        self._apply_thumbs_visibility()
        if persist:
            self._save_viewer_prefs()

    def _on_thumbs_toggled(self, checked: bool) -> None:
        if self._thumbs_guard:
            return
        self._set_thumbs_visible(bool(checked), persist=True)

    def _apply_thumbs_visibility(self) -> None:
        multi = len(self._images) > 1
        self.thumbs_button.setVisible(multi)
        self.thumbs_button.setText("隐藏缩略图" if self._show_thumbs else "显示缩略图")
        self._thumb_holder.setVisible(multi and self._show_thumbs)
        for widget in (self.thumb_list,):
            widget.setVisible(multi and self._show_thumbs)
        try:
            self.layout().activate()
        except Exception:  # noqa: BLE001
            pass
        QTimer.singleShot(0, self._render)

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self.setFocus()
        if not self._ready_for_user_resize:
            QTimer.singleShot(0, self._enable_user_resize)

    def _build_thumbnails(self) -> None:
        for i, image in enumerate(self._images):
            item = QListWidgetItem()
            item.setSizeHint(QSize(104, 70))
            title = self._titles[i] if i < len(self._titles) and self._titles[i] else f"图片 {i + 1}"
            item.setToolTip(f"{i + 1}. {title}")
            item.setData(Qt.ItemDataRole.UserRole, False)
            self.thumb_list.addItem(item)
            self._thumb_items.append(item)

    def _ensure_thumbnails(self, center: int) -> None:
        count = len(self._images)
        start = max(0, center - 5)
        end = min(count, center + 6)
        for i in range(start, end):
            item = self._thumb_items[i]
            if item.data(Qt.ItemDataRole.UserRole):
                continue
            try:
                pixmap, _img = load_preview(self._images[i], max_size=(184, 120))
                if not pixmap.isNull():
                    item.setIcon(QIcon(pixmap))
                    item.setData(Qt.ItemDataRole.UserRole, True)
            except Exception:  # noqa: BLE001
                item.setText("!")

    def _on_thumb_clicked(self, item: QListWidgetItem) -> None:
        row = self.thumb_list.row(item)
        if row >= 0 and row != self.current_index:
            self.set_index(row, notify=True)

    def set_index(self, index: int, notify: bool = True) -> None:
        count = len(self._images)
        if count == 0:
            self.current_index = 0
            self._pixmap = None
            self.title_label.setText("图片查看")
            self.counter_label.setText("")
            self.image_label.setPixmap(QPixmap())
            self.image_label.setText("没有可查看的图片")
            set_active(self.prev_button, False)
            set_active(self.next_button, False)
            set_active(self.save_button, False)
            for button in (self.zoom_out_button, self.zoom_in_button,
                           self.zoom_fit_button, self.zoom_actual_button):
                set_active(button, False)
            self.zoom_label.setText("适应")
            self._thumb_holder.setVisible(False)
            self.thumbs_button.setVisible(False)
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
        set_active(self.prev_button, multi)
        set_active(self.next_button, multi)
        set_active(self.save_button, count > 0)
        for button in (self.zoom_out_button, self.zoom_in_button,
                       self.zoom_fit_button, self.zoom_actual_button):
            set_active(button, count > 0)
        self._thumbs_guard = True
        self.thumbs_button.setChecked(self._show_thumbs)
        self._thumbs_guard = False
        self._apply_thumbs_visibility()
        self.hint_label.setText(
            "← / → 或 A / D 切换 · Home / End 首尾 · +/-/滚轮缩放 · 放大后左键/中键拖拽平移 · 0 适应 · 1 原尺寸 · T 缩略图 · S 保存 · Esc 关闭"
            if multi else
            "+/- 或滚轮缩放 · 放大后左键/中键拖拽平移 · 0 适应 · 1 原尺寸 · S 保存 · Esc 关闭"
        )
        self.hint_label.setToolTip(self.hint_label.text())
        if multi:
            self._ensure_thumbnails(index)
            self.thumb_list.blockSignals(True)
            self.thumb_list.setCurrentRow(index)
            item = self.thumb_list.item(index)
            if item is not None:
                self.thumb_list.scrollToItem(item, QAbstractItemView.ScrollHint.EnsureVisible)
            self.thumb_list.blockSignals(False)
        cached = self._cache.get(index)
        if cached is None:
            try:
                pixmap, _img = load_preview(self._images[index], max_size=(2560, 2560))
            except Exception as exc:  # noqa: BLE001
                self._pixmap = None
                self.image_label.setPixmap(QPixmap())
                self.image_label.setText(f"无法加载图片：{exc}")
                return
            cached = pixmap
            self._cache[index] = cached
            while len(self._cache) > 6:
                self._cache.pop(next(iter(self._cache)))
        self._pixmap = cached
        self._render()

    def _viewport_size(self) -> QSize:
        target = self.image_scroll.viewport().size()
        if target.width() <= 8 or target.height() <= 8:
            target = QSize(900, 560)
        return target

    def _compute_fit_scale(self) -> float:
        if self._pixmap is None or self._pixmap.isNull():
            return 1.0
        target = self._viewport_size()
        pw = max(1, self._pixmap.width())
        ph = max(1, self._pixmap.height())
        return max(0.01, min(target.width() / pw, target.height() / ph))

    def _effective_scale(self) -> float:
        if self._zoom is None:
            return self._fit_scale
        return self._zoom

    def _update_zoom_label(self) -> None:
        if self._zoom is None:
            self.zoom_label.setText(f"适应 {int(round(self._fit_scale * 100))}%")
            self.zoom_label.setToolTip(f"当前适应窗口，实际缩放 {self._fit_scale * 100:.0f}%")
        else:
            self.zoom_label.setText(f"{int(round(self._zoom * 100))}%")
            self.zoom_label.setToolTip(f"当前缩放 {self._zoom * 100:.0f}%")
        set_active(self.zoom_in_button, self._zoom is None or self._zoom < 8.0)
        set_active(self.zoom_out_button, self._zoom is None or self._zoom > 0.05)

    def _set_zoom(self, zoom: Optional[float]) -> None:
        if zoom is not None:
            zoom = max(0.05, min(8.0, float(zoom)))
        self._zoom = zoom
        self._render()

    def zoom_in(self) -> None:
        if self._pixmap is None or self._pixmap.isNull():
            return
        self._fit_scale = self._compute_fit_scale()
        self._set_zoom(self._effective_scale() * 1.25)

    def zoom_out(self) -> None:
        if self._pixmap is None or self._pixmap.isNull():
            return
        self._fit_scale = self._compute_fit_scale()
        self._set_zoom(self._effective_scale() / 1.25)

    def zoom_fit(self) -> None:
        self._set_zoom(None)

    def zoom_actual(self) -> None:
        self._set_zoom(1.0)

    def _zoom_by(self, factor: float) -> None:
        if self._pixmap is None or self._pixmap.isNull():
            return
        self._fit_scale = self._compute_fit_scale()
        self._set_zoom(self._effective_scale() * factor)

    def _is_pannable(self) -> bool:
        hbar = self.image_scroll.horizontalScrollBar()
        vbar = self.image_scroll.verticalScrollBar()
        return hbar.maximum() > hbar.minimum() or vbar.maximum() > vbar.minimum()

    def _update_pan_cursor(self) -> None:
        cursor = Qt.CursorShape.OpenHandCursor if self._is_pannable() else Qt.CursorShape.ArrowCursor
        if self._panning:
            cursor = Qt.CursorShape.ClosedHandCursor
        for widget in (self.image_scroll.viewport(), self.image_label):
            if widget is not None:
                widget.setCursor(cursor)

    def _scroll_pointer_anchor(self) -> tuple[float, float]:
        """记录视口内滚动位置比例；缩放后以指针位置为锚点恢复滚动。"""
        hbar = self.image_scroll.horizontalScrollBar()
        vbar = self.image_scroll.verticalScrollBar()
        hm = hbar.maximum() - hbar.minimum()
        vm = vbar.maximum() - vbar.minimum()
        return ((hbar.value() - hbar.minimum()) / hm if hm > 0 else 0.5,
                (vbar.value() - vbar.minimum()) / vm if vm > 0 else 0.5)

    def _restore_scroll_anchor(self, anchor: tuple[float, float]) -> None:
        hbar = self.image_scroll.horizontalScrollBar()
        vbar = self.image_scroll.verticalScrollBar()
        hbar.setValue(hbar.minimum() + int(round(anchor[0] * (hbar.maximum() - hbar.minimum()))))
        vbar.setValue(vbar.minimum() + int(round(anchor[1] * (vbar.maximum() - vbar.minimum()))))

    def eventFilter(self, obj, event) -> bool:  # noqa: N802
        if obj in (self.image_scroll.viewport(), self.image_label):
            etype = event.type()
            if etype == QEvent.Type.Wheel:
                delta = event.angleDelta().y()
                if delta:
                    self._zoom_by(1.15 if delta > 0 else 1 / 1.15)
                    event.accept()
                    return True
            if etype == QEvent.Type.MouseButtonPress and event.button() in (
                    Qt.MouseButton.LeftButton, Qt.MouseButton.MiddleButton):
                if self._is_pannable():
                    self._panning = True
                    self._pan_start_global = event.globalPosition()
                    self._pan_start_h = self.image_scroll.horizontalScrollBar().value()
                    self._pan_start_v = self.image_scroll.verticalScrollBar().value()
                    self._update_pan_cursor()
                    event.accept()
                    return True
            elif etype == QEvent.Type.MouseMove and self._panning:
                if self._pan_start_global is not None:
                    delta = event.globalPosition() - self._pan_start_global
                    self.image_scroll.horizontalScrollBar().setValue(self._pan_start_h - int(round(delta.x())))
                    self.image_scroll.verticalScrollBar().setValue(self._pan_start_v - int(round(delta.y())))
                event.accept()
                return True
            elif etype == QEvent.Type.MouseButtonRelease and self._panning and event.button() in (
                    Qt.MouseButton.LeftButton, Qt.MouseButton.MiddleButton):
                self._panning = False
                self._pan_start_global = None
                self._update_pan_cursor()
                event.accept()
                return True
        return super().eventFilter(obj, event)

    def _render(self) -> None:
        if not hasattr(self, "image_label"):
            return
        if self._pixmap is None or self._pixmap.isNull():
            self._update_zoom_label()
            return
        self._fit_scale = self._compute_fit_scale()
        scale = self._effective_scale()
        pw = max(1, self._pixmap.width())
        ph = max(1, self._pixmap.height())
        scaled_size = QSize(max(1, int(round(pw * scale))), max(1, int(round(ph * scale))))
        scaled = self._pixmap.scaled(scaled_size, Qt.AspectRatioMode.KeepAspectRatio,
                                     Qt.TransformationMode.SmoothTransformation)
        target = self._viewport_size()
        if scaled.width() > target.width() or scaled.height() > target.height():
            self.image_label.setMinimumSize(scaled.size())
        else:
            self.image_label.setMinimumSize(1, 1)
        self.image_label.setText("")
        self.image_label.setPixmap(scaled)
        self._update_zoom_label()
        self._update_pan_cursor()

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        if hasattr(self, "width_spin") and not self._syncing_size:
            if self._ready_for_user_resize and not self._applying_size:
                self._adaptive_mode = False
                self._sync_size_controls_from_window()
            elif not self._adaptive_mode:
                self._syncing_size = True
                self.width_spin.setValue(self.width())
                self.height_spin.setValue(self.height())
                self._syncing_size = False
        self._render()

    def _gallery_signature(self) -> tuple[Any, ...]:
        count = len(self._images)
        if count == 0:
            return (0,)
        first = self._images[0]
        last = self._images[-1]
        first_key = str(first) if isinstance(first, (str, Path)) else id(first)
        last_key = str(last) if isinstance(last, (str, Path)) else id(last)
        title = self._titles[-1] if self._titles else ""
        return (count, first_key, last_key, title)

    @staticmethod
    def _same_gallery_image(a: Any, b: Any) -> bool:
        if isinstance(a, (str, Path)) and isinstance(b, (str, Path)):
            return str(a) == str(b)
        return a is b

    def _rebuild_thumbnails(self) -> None:
        self.thumb_list.blockSignals(True)
        self.thumb_list.clear()
        self._thumb_items = []
        self._cache.clear()
        self._build_thumbnails()
        self.thumb_list.blockSignals(False)

    def _refresh_from_provider(self) -> None:
        """批量/接口任务运行期间实时同步新增结果，停留在末尾时自动跟随最新图片。"""
        if self._data_provider is None or self._provider_refreshing:
            return
        self._provider_refreshing = True
        try:
            data = self._data_provider()
            if not data or len(data) < 4:
                return
            new_images = list(data[0])
            new_titles = list(data[2] or [])
            new_on_change = data[3]
            if not new_images:
                return
            old_images = self._images
            old_count = len(old_images)
            old_index = self.current_index
            old_source = old_images[old_index] if 0 <= old_index < old_count else None
            sig = (len(new_images),
                   str(new_images[0]) if isinstance(new_images[0], (str, Path)) else id(new_images[0]),
                   str(new_images[-1]) if isinstance(new_images[-1], (str, Path)) else id(new_images[-1]),
                   new_titles[-1] if new_titles else "")
            if sig == self._last_gallery_sig and len(new_images) == len(self._images):
                return
            follow_tail = old_count > 0 and old_index >= old_count - 1 and len(new_images) > old_count
            self._images = new_images
            self._titles = new_titles
            self._on_index_changed = new_on_change
            self._last_gallery_sig = sig
            self._rebuild_thumbnails()
            if follow_tail:
                new_index = len(new_images) - 1
            else:
                new_index = min(old_index, len(new_images) - 1)
                if old_source is not None:
                    for i, candidate in enumerate(new_images):
                        if self._same_gallery_image(candidate, old_source):
                            new_index = i
                            break
            changed = new_index != old_index or len(new_images) != old_count
            self.set_index(new_index, notify=changed)
        except Exception:  # noqa: BLE001
            pass
        finally:
            self._provider_refreshing = False

    def _save_current_image(self) -> None:
        if not self._images:
            return
        source = self._images[self.current_index % len(self._images)]
        try:
            if isinstance(source, (str, Path)):
                source_path = Path(source).expanduser()
                default_name = source_path.name or f"image_{self.current_index + 1}.png"
                fallback_dir = str(source_path.parent)
            else:
                suffix = Path(str(source)).suffix if isinstance(source, (bytes, bytearray)) else ""
                default_name = f"image_{self.current_index + 1:05d}{suffix or '.png'}"
                fallback_dir = str(Path.home())
            initial_dir = ""
            if self._config is not None:
                try:
                    initial_dir = self._config.recent_dir("image_save") or ""
                    if not initial_dir:
                        initial_dir = str(self._config.get("default_output_dir", "") or "")
                except Exception:  # noqa: BLE001
                    initial_dir = ""
            initial_dir = initial_dir or fallback_dir
            path, _ = QFileDialog.getSaveFileName(
                self, "保存图片到本地", str(Path(initial_dir) / default_name),
                "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff);;所有文件 (*)")
            if not path:
                return
            saved = save_image_to_path(source, path)
            if self._config is not None:
                try:
                    self._config.push_recent_dir(Path(saved).parent, "image_save")
                    self._config.save()
                except Exception:  # noqa: BLE001
                    pass
            old_hint = self.hint_label.text()
            message = f"已保存：{Path(saved).name}"
            self.hint_label.setText(message)
            QTimer.singleShot(2500, lambda: self.hint_label.setText(old_hint)
                               if self.hint_label.text() == message else None)
        except Exception as exc:  # noqa: BLE001
            old_hint = self.hint_label.text()
            message = f"保存失败：{exc}"
            self.hint_label.setText(message)
            QTimer.singleShot(3000, lambda: self.hint_label.setText(old_hint)
                               if self.hint_label.text() == message else None)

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
        if key == Qt.Key.Key_T and len(self._images) > 1:
            self._set_thumbs_visible(not self._show_thumbs, persist=True)
            event.accept()
            return
        if key == Qt.Key.Key_S:
            self._save_current_image()
            event.accept()
            return
        if key in (Qt.Key.Key_Plus, Qt.Key.Key_Equal):
            self.zoom_in()
            event.accept()
            return
        if key in (Qt.Key.Key_Minus, Qt.Key.Key_Underscore):
            self.zoom_out()
            event.accept()
            return
        if key == Qt.Key.Key_0:
            self.zoom_fit()
            event.accept()
            return
        if key == Qt.Key.Key_1:
            self.zoom_actual()
            event.accept()
            return
        if key == Qt.Key.Key_Escape:
            self.accept()
            event.accept()
            return
        super().keyPressEvent(event)


class ImagePreview(QFrame):
    """自适应缩略预览组件，支持点击查看大图、键盘左右切换与空状态插画。"""

    def __init__(self, parent: Optional[QWidget] = None, min_height: int = 190) -> None:
        super().__init__(parent)
        self.setObjectName("card")
        self.setMinimumHeight(min_height)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 8, 8, 8)
        layout.setSpacing(4)
        self.label = QLabel("")
        self.label.setObjectName("hint")
        self.label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.label.setMinimumHeight(min_height - 16)
        # 预览图由 _render 按控件实际尺寸缩放：不能让 QLabel 中的 pixmap 反向撑大最小宽度，
        # 否则大图加载后窗口缩窄时预览会把整页顶出横向滚动条。
        self.label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Ignored)
        self.label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.label, 1)
        self.empty_label = QLabel("")
        self.empty_label.setObjectName("hint")
        self.empty_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.empty_label.setWordWrap(True)
        self.empty_label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.empty_label)
        self.tip_label = QLabel("")
        self.tip_label.setObjectName("hint")
        self.tip_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.tip_label.setFixedHeight(16)
        self.tip_label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        layout.addWidget(self.tip_label)
        self.image: Optional[Image.Image] = None
        self._source_pil: Optional[Image.Image] = None
        self._source_pixmap: Optional[QPixmap] = None
        self._source_ref: Any = None
        self._gallery_images: list[Any] = []
        self._gallery_titles: list[str] = []
        self._gallery_index = 0
        self._gallery_on_change: Optional[Callable[[int], None]] = None
        self._gallery_provider: Optional[Callable[[], tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]]] = None
        self._empty_pixmap = asset_pixmap("empty_preview.png", 88, 60)
        self.clear("暂无预览")

    def set_image(self, image: Any) -> None:
        pixmap, img = load_preview(image)
        self.image = img
        self._source_pil = img
        self._source_pixmap = pixmap
        self._source_ref = image
        self._gallery_images = []
        self._gallery_titles = []
        self._gallery_index = 0
        self._gallery_on_change = None
        self._gallery_provider = None
        self.empty_label.setText("")
        self.empty_label.setVisible(False)
        self._update_interactivity()
        self._render()

    def set_gallery(self, images: Iterable[Any], current_index: int = 0,
                    titles: Optional[Iterable[str]] = None,
                    on_index_changed: Optional[Callable[[int], None]] = None,
                    provider: Optional[Callable[[], tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]]] = None) -> None:
        """设置多图切换列表；点击预览后可在查看器中用键盘左右切换。"""
        self._gallery_images = list(images)
        self._gallery_titles = list(titles or [])
        self._gallery_index = max(0, min(int(current_index), max(0, len(self._gallery_images) - 1)))
        self._gallery_on_change = on_index_changed
        self._gallery_provider = provider
        self._update_interactivity()

    def viewer_data(self) -> tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]:
        if self._gallery_images:
            return list(self._gallery_images), self._gallery_index, list(self._gallery_titles), self._gallery_on_change
        if self._source_ref is not None:
            return [self._source_ref], 0, [], None
        return [], 0, [], None

    def viewer_provider(self) -> Optional[Callable[[], tuple[list[Any], int, list[str], Optional[Callable[[int], None]]]]]:
        return self._gallery_provider if self._gallery_images else None

    def current_source(self) -> Any:
        """返回当前预览对应的源对象（图片路径或 PIL 图像），空预览返回 None。"""
        return self._source_ref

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
        self._source_ref = None
        self._gallery_images = []
        self._gallery_titles = []
        self._gallery_index = 0
        self._gallery_on_change = None
        self._gallery_provider = None
        self._update_interactivity()
        self.image_label_clear(message)

    def image_label_clear(self, message: str) -> None:
        if not self._empty_pixmap.isNull():
            self.label.setPixmap(self._empty_pixmap)
            self.label.setText("")
            self.empty_label.setText(message or "")
            self.empty_label.setVisible(bool(message))
        else:
            self.label.setPixmap(QPixmap())
            self.label.setText(message or "")
            self.empty_label.setText("")
            self.empty_label.setVisible(False)

    def _open_viewer(self) -> None:
        images, index, titles, on_change = self.viewer_data()
        if not images:
            return
        dialog = ImageViewerDialog(images, index, titles=titles, on_index_changed=on_change,
                                   parent=self.window(), config=getattr(self.window(), "config", None),
                                   data_provider=self.viewer_provider())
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
        self.empty_label.setText("")
        self.empty_label.setVisible(False)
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
        win = self.window()
        theme = getattr(win, "theme", None)
        pal = getattr(theme, "palette", None) if theme is not None else None
        if isinstance(pal, dict):
            mapping = {"busy": pal.get("accent", "#2E6BE6"), "success": pal.get("success", "#138A55"),
                       "error": pal.get("error", "#C0392B"), "warning": pal.get("warning", "#B26A00"),
                       "idle": pal.get("muted", "#6C7A90")}
        else:
            mapping = {"busy": "#2E6BE6", "success": "#138A55", "error": "#C0392B",
                       "warning": "#B26A00", "idle": "#6C7A90"}
        self.status_label.setText(text)
        self.status_label.setStyleSheet(f"color: {mapping.get(kind, mapping['idle'])}; font-weight: 700; background: transparent;")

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
    """主窗口顶部轻量提示条；可附带点击动作（如打开系统设置页）。"""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setVisible(False)
        self.setWordWrap(True)
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._timer = None
        self._action: Optional[Callable[[], Any]] = None
        self._action_text = ""

    def show_message(self, message: str, kind: str = "info", timeout_ms: int = 3200,
                     action_text: str = "", action: Optional[Callable[[], Any]] = None) -> None:
        import html as _html
        from PySide6.QtCore import QTimer
        colors = {"success": "#138A55", "error": "#C0392B", "warning": "#B26A00"}
        color = colors.get(kind, "#2E6BE6")
        self._action = action if callable(action) else None
        self._action_text = str(action_text or "")
        if self._action is not None:
            body = _html.escape(str(message)).replace("\n", "<br>")
            label = _html.escape(self._action_text or "点击打开")
            self.setTextFormat(Qt.TextFormat.RichText)
            self.setText(f"{body}<br><u>{label} →</u>")
            self.setCursor(Qt.CursorShape.PointingHandCursor)
            self.setToolTip(self._action_text or "点击打开对应页面")
            timeout_ms = max(int(timeout_ms), 8000)
        else:
            self.setTextFormat(Qt.TextFormat.PlainText)
            self.setText(str(message))
            self.unsetCursor()
            self.setToolTip("")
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
        self._timer.timeout.connect(self._expire)
        self._timer.start(timeout_ms)

    def _expire(self) -> None:
        self._action = None
        self._action_text = ""
        self.unsetCursor()
        self.setToolTip("")
        self.setVisible(False)

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        if self._action is not None and event.button() == Qt.MouseButton.LeftButton:
            action = self._action
            self._expire()
            try:
                action()
            except Exception:  # noqa: BLE001
                pass
            event.accept()
            return
        super().mouseReleaseEvent(event)


def make_scroll_body(tab: QWidget, spacing: int = 10) -> QVBoxLayout:
    """为页签创建可垂直滚动的内容区，返回内容纵向布局。"""
    from PySide6.QtWidgets import QScrollArea
    outer = QVBoxLayout(tab)
    outer.setContentsMargins(0, 0, 0, 0)
    outer.setSpacing(0)
    scroll = QScrollArea()
    scroll.setWidgetResizable(True)
    scroll.setFrameShape(QFrame.Shape.NoFrame)
    scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
    content = QWidget()
    content.setObjectName("tabContent")
    body = QVBoxLayout(content)
    body.setContentsMargins(22, 14, 22, 20)
    body.setSpacing(spacing + 2)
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
