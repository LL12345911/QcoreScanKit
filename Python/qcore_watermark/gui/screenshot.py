"""屏幕截图框选组件：截取指定屏幕区域并保存为 PNG，用于扫码识别页的截图识别。"""

from __future__ import annotations

import ctypes
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

from PySide6.QtCore import QPoint, QRect, Qt, Signal
from PySide6.QtGui import QColor, QFont, QFontMetrics, QGuiApplication, QPainter, QPen, QPixmap, QScreen
from PySide6.QtWidgets import QWidget


def macos_screen_capture_allowed(request: bool = True) -> bool:
    """检查 macOS 屏幕录制权限；首次调用可触发系统授权提示。

    非 macOS 平台或无法检测权限时返回 True，由 grabWindow 结果兜底判断。
    """
    if sys.platform != "darwin":
        return True
    try:
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        preflight = cg.CGPreflightScreenCaptureAccess
        preflight.restype = ctypes.c_bool
        if preflight():
            return True
        if request:
            req = cg.CGRequestScreenCaptureAccess
            req.restype = ctypes.c_bool
            req()
        return False
    except Exception:  # noqa: BLE001
        return True


def open_screen_recording_settings() -> bool:
    """跳转到 macOS 系统设置的“隐私与安全性 → 屏幕录制”页面。"""
    if sys.platform != "darwin":
        return False
    url = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    try:
        subprocess.Popen(["/usr/bin/open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True
    except Exception:  # noqa: BLE001
        try:
            from PySide6.QtCore import QUrl
            from PySide6.QtGui import QDesktopServices
            return bool(QDesktopServices.openUrl(QUrl(url)))
        except Exception:  # noqa: BLE001
            return False


def screenshot_cache_dir() -> Path:
    """返回截图识别临时文件缓存目录。"""
    import tempfile

    target = Path(tempfile.gettempdir()) / "qcore_watermark_screenshots"
    target.mkdir(parents=True, exist_ok=True)
    return target


def save_screenshot_image(image, prefix: str = "screenshot") -> Path:
    """把 QImage / QPixmap 保存为 PNG，返回文件路径。"""
    from PySide6.QtGui import QImage

    if isinstance(image, QPixmap):
        image = image.toImage()
    if not isinstance(image, QImage) or image.isNull():
        raise ValueError("截图图片为空")
    path = screenshot_cache_dir() / f"{prefix}_{time.strftime('%Y%m%d_%H%M%S')}_{time.time_ns() % 1_000_000_000}.png"
    if not image.save(str(path), "PNG"):
        raise OSError(f"保存截图失败：{path}")
    return path


def crop_screenshot_pixmap(pixmap: QPixmap, logical_rect: QRect, widget_size) -> QPixmap:
    """按控件逻辑坐标裁剪屏幕截图，自动处理 Retina / 高 DPI 像素比例。"""
    if pixmap.isNull() or logical_rect.width() <= 0 or logical_rect.height() <= 0:
        return QPixmap()
    w = max(1, int(widget_size.width()))
    h = max(1, int(widget_size.height()))
    sx = pixmap.width() / float(w)
    sy = pixmap.height() / float(h)
    pixel_rect = QRect(
        int(round(logical_rect.x() * sx)),
        int(round(logical_rect.y() * sy)),
        max(1, int(round(logical_rect.width() * sx))),
        max(1, int(round(logical_rect.height() * sy))),
    ).intersected(pixmap.rect())
    if pixel_rect.isEmpty():
        return QPixmap()
    return pixmap.copy(pixel_rect)


class ScreenshotOverlay(QWidget):
    """全屏半透明遮罩：显示当前屏幕截图，拖拽框选区域后发出 captured(path)。"""

    captured = Signal(str)
    cancelled = Signal()
    failed = Signal(str)

    def __init__(self, background: QPixmap, screen_geometry: QRect,
                 screen: Optional[QScreen] = None, parent: Optional[QWidget] = None) -> None:
        super().__init__(
            parent,
            Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
            | Qt.WindowType.Window,
        )
        self._background = background
        self._screen = screen
        self._origin: Optional[QPoint] = None
        self._current: Optional[QPoint] = None
        self._finished = False
        self._warning = ""
        self._shown_at = time.monotonic()
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose, True)
        self.setCursor(Qt.CursorShape.CrossCursor)
        self.setMouseTracking(True)
        self.setWindowModality(Qt.WindowModality.ApplicationModal)
        self.setGeometry(screen_geometry)

    # ------------------------------------------------------------------ 生命周期
    def open_overlay(self) -> None:
        self.show()
        self.raise_()
        self.activateWindow()
        self.setFocus(Qt.FocusReason.ActiveWindowFocusReason)

    def _finish(self) -> None:
        if self._finished:
            return
        self._finished = True
        self.close()

    def _cancel(self) -> None:
        if self._finished:
            return
        self.cancelled.emit()
        self._finish()

    def _selection_rect(self) -> QRect:
        if self._origin is None or self._current is None:
            return QRect()
        return QRect(self._origin, self._current).normalized()

    # ------------------------------------------------------------------ 绘制
    def paintEvent(self, _event) -> None:  # noqa: N802
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        painter.drawPixmap(self.rect(), self._background)

        selection = self._selection_rect()
        dim = QColor(0, 0, 0, 130)
        if selection.width() > 0 and selection.height() > 0:
            # 选区内保持原图亮度，选区外压暗
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(dim)
            painter.drawRect(QRect(0, 0, self.width(), selection.top()))
            painter.drawRect(QRect(0, selection.bottom() + 1, self.width(),
                                   max(0, self.height() - selection.bottom() - 1)))
            painter.drawRect(QRect(0, selection.top(), selection.left(), selection.height()))
            painter.drawRect(QRect(selection.right() + 1, selection.top(),
                                   max(0, self.width() - selection.right() - 1), selection.height()))
            pen = QPen(QColor("#4C8DFF"), 2)
            painter.setPen(pen)
            painter.setBrush(Qt.BrushStyle.NoBrush)
            painter.drawRect(selection.adjusted(0, 0, -1, -1))
            painter.setPen(QColor("#FFFFFF"))
            painter.setFont(QFont("", 10))
            size_text = f"{selection.width()} × {selection.height()}"
            text_rect = QRect(selection.left(), max(0, selection.top() - 24),
                              max(120, selection.width()), 22)
            painter.drawText(text_rect, Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter,
                             f" {size_text} ")
        else:
            painter.fillRect(self.rect(), dim)

        # 悬浮提示：避开 macOS 菜单栏 / 刘海，使用圆角浮层保证可读性
        font = QFont("", 13, QFont.Weight.DemiBold)
        painter.setFont(font)
        metrics = QFontMetrics(font)
        hint = "按住鼠标左键拖拽框选区域，松开后自动识别 · Esc 或右键取消"
        pill_w = min(self.width() - 40, max(420, metrics.horizontalAdvance(hint) + 36))
        pill_h = 38
        pill_x = max(20, (self.width() - pill_w) // 2)
        pill_y = 42 if self.height() > 120 else 10
        painter.setPen(Qt.PenStyle.NoPen)
        painter.setBrush(QColor(18, 20, 24, 220))
        painter.drawRoundedRect(QRect(pill_x, pill_y, pill_w, pill_h), 12, 12)
        painter.setPen(QColor("#FFFFFF"))
        painter.drawText(QRect(pill_x, pill_y, pill_w, pill_h),
                         Qt.AlignmentFlag.AlignCenter, hint)

        if self._warning:
            warn_font = QFont("", 11, QFont.Weight.Medium)
            painter.setFont(warn_font)
            warn_metrics = QFontMetrics(warn_font)
            warn_w = min(self.width() - 40, max(300, warn_metrics.horizontalAdvance(self._warning) + 32))
            warn_h = 32
            warn_x = max(20, (self.width() - warn_w) // 2)
            warn_y = pill_y + pill_h + 10
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(QColor(120, 72, 12, 230))
            painter.drawRoundedRect(QRect(warn_x, warn_y, warn_w, warn_h), 10, 10)
            painter.setPen(QColor("#FFE7B8"))
            painter.drawText(QRect(warn_x, warn_y, warn_w, warn_h),
                             Qt.AlignmentFlag.AlignCenter, self._warning)
        painter.end()

    # ------------------------------------------------------------------ 输入
    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton:
            self._warning = ""
            self._origin = event.position().toPoint()
            self._current = self._origin
            self.setFocus(Qt.FocusReason.MouseFocusReason)
            self.update()
        elif event.button() == Qt.MouseButton.RightButton:
            self._cancel()

    def mouseMoveEvent(self, event) -> None:  # noqa: N802
        if self._origin is not None:
            self._current = event.position().toPoint()
            self.update()

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        if event.button() != Qt.MouseButton.LeftButton or self._origin is None:
            return
        self._current = event.position().toPoint()
        rect = self._selection_rect().intersected(self.rect())
        if rect.width() < 4 or rect.height() < 4:
            self._origin = None
            self._current = None
            self._warning = "请按住鼠标左键拖拽框选区域，单击不会触发截图"
            self.update()
            return
        cropped = crop_screenshot_pixmap(self._background, rect, self.size())
        if cropped.isNull():
            self.failed.emit("框选区域无效，请重新截图")
            self._finish()
            return
        try:
            path = save_screenshot_image(cropped, "screenshot")
        except Exception as exc:  # noqa: BLE001
            self.failed.emit(f"保存截图失败：{exc}")
            self._finish()
            return
        self.captured.emit(str(path))
        self._finish()

    def keyPressEvent(self, event) -> None:  # noqa: N802
        if event.key() == Qt.Key.Key_Escape:
            self._cancel()
            return
        super().keyPressEvent(event)
