"""生成 Python GUI 使用的图标与空状态插画资源。

用法：cd Python && QT_QPA_PLATFORM=offscreen .venv/bin/python packaging/make_gui_assets.py
所有资源输出到 qcore_watermark/gui/assets/，均为透明底 PNG，支持浅色/深色主题。
"""

from __future__ import annotations

import math
import os
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PIL import Image
from PySide6.QtCore import QPointF, QRectF, Qt
from PySide6.QtGui import (
    QBrush, QColor, QGuiApplication, QImage, QLinearGradient, QPainter, QPainterPath,
    QPen, QPolygonF,
)

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "qcore_watermark" / "gui" / "assets"
PACKAGING = Path(__file__).resolve().parent

MUTED = "#93A6C4"
ACTIVE = "#FFFFFF"
ACCENT = "#4C84E8"
ACCENT_LIGHT = "#8FB6FF"
SOFT = "#EAF1FF"

app = QGuiApplication.instance() or QGuiApplication([])


def _canvas(width: int, height: int) -> tuple[QImage, QPainter]:
    image = QImage(width, height, QImage.Format.Format_ARGB32_Premultiplied)
    image.fill(Qt.GlobalColor.transparent)
    painter = QPainter(image)
    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    return image, painter


def _pen(color: str, width: float = 4.2) -> QPen:
    pen = QPen(QColor(color), width)
    pen.setCapStyle(Qt.PenCapStyle.RoundCap)
    pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
    return pen


def _save(image: QImage, name: str) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    image.save(str(OUT / name), "PNG")


def _photo_frame(p: QPainter, rect: QRectF, color: str, width: float = 3.6) -> None:
    p.setPen(_pen(color, width))
    p.setBrush(Qt.BrushStyle.NoBrush)
    p.drawRoundedRect(rect, 5, 5)
    left = rect.left()
    top = rect.top()
    w = rect.width()
    h = rect.height()
    p.drawEllipse(QPointF(left + w * 0.30, top + h * 0.32), w * 0.075, w * 0.075)
    path = QPainterPath()
    path.moveTo(left + w * 0.12, top + h * 0.80)
    path.lineTo(left + w * 0.40, top + h * 0.50)
    path.lineTo(left + w * 0.58, top + h * 0.68)
    path.lineTo(left + w * 0.72, top + h * 0.56)
    path.lineTo(left + w * 0.88, top + h * 0.78)
    p.drawPath(path)


def _draw_nav_icon(name: str, color: str) -> QImage:
    image, p = _canvas(64, 64)
    p.setPen(_pen(color))
    p.setBrush(Qt.BrushStyle.NoBrush)
    if name == "generate":
        _photo_frame(p, QRectF(7, 13, 38, 34), color)
        p.setPen(_pen(color, 4.0))
        p.drawLine(QPointF(51, 9), QPointF(51, 23))
        p.drawLine(QPointF(44, 16), QPointF(58, 16))
    elif name == "codegen":
        p.setPen(_pen(color, 3.6))
        for x, y in ((9, 9), (36, 9), (9, 36)):
            p.drawRoundedRect(QRectF(x, y, 19, 19), 3.5, 3.5)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QBrush(QColor(color)))
        for x, y in ((16, 16), (43, 16), (16, 43)):
            p.drawRoundedRect(QRectF(x, y, 5, 5), 1.2, 1.2)
        for x, y in ((36, 36), (47, 36), (36, 47), (47, 47)):
            p.drawRoundedRect(QRectF(x, y, 8, 8), 1.8, 1.8)
    elif name == "decode":
        p.setPen(_pen(color, 3.8))
        for path_points in (
            ((9, 21), (9, 9), (21, 9)),
            ((43, 9), (55, 9), (55, 21)),
            ((55, 43), (55, 55), (43, 55)),
            ((21, 55), (9, 55), (9, 43)),
        ):
            path = QPainterPath()
            path.moveTo(*path_points[0])
            path.lineTo(*path_points[1])
            path.lineTo(*path_points[2])
            p.drawPath(path)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QBrush(QColor(color)))
        for x, y, w in ((19, 20, 3.2), (25.5, 20, 5.0), (34, 20, 3.2), (40.5, 20, 5.0)):
            p.drawRoundedRect(QRectF(x, y, w, 8), 1.2, 1.2)
            p.drawRoundedRect(QRectF(x, 36, w, 8), 1.2, 1.2)
        p.setPen(_pen(color, 3.2))
        p.drawLine(QPointF(13, 32), QPointF(51, 32))
    elif name == "extract":
        _photo_frame(p, QRectF(7, 12, 38, 34), color)
        p.setPen(_pen(color, 4.0))
        p.drawLine(QPointF(52, 26), QPointF(52, 50))
        p.drawLine(QPointF(45, 43), QPointF(52, 50))
        p.drawLine(QPointF(59, 43), QPointF(52, 50))
    elif name == "blind":
        path = QPainterPath()
        path.moveTo(7, 32)
        path.cubicTo(19, 14, 45, 14, 57, 32)
        path.cubicTo(45, 50, 19, 50, 7, 32)
        p.drawPath(path)
        p.setBrush(QBrush(QColor(color)))
        p.drawEllipse(QPointF(32, 32), 7.0, 7.0)
    elif name == "batch":
        p.setPen(_pen(color, 3.8))
        for dx, dy in ((10, 0), (5, 7), (0, 14)):
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.drawRoundedRect(QRectF(14 + dx, 10 + dy, 34, 28), 5, 5)
        p.setPen(_pen(color, 3.6))
        p.drawLine(QPointF(23, 45), QPointF(43, 45))
    elif name == "api":
        p.drawEllipse(QPointF(32, 32), 21, 21)
        p.drawEllipse(QPointF(32, 32), 9, 21)
        p.drawLine(QPointF(11, 32), QPointF(53, 32))
        p.drawArc(QRectF(15, 12, 34, 18), 200 * 16, 140 * 16)
        p.drawArc(QRectF(15, 34, 34, 18), 20 * 16, 140 * 16)
    elif name == "attack":
        path = QPainterPath()
        path.moveTo(32, 7)
        path.lineTo(53, 14)
        path.lineTo(53, 31)
        path.cubicTo(53, 44, 44, 53, 32, 58)
        path.cubicTo(20, 53, 11, 44, 11, 31)
        path.lineTo(11, 14)
        path.closeSubpath()
        p.drawPath(path)
        bolt = QPainterPath()
        bolt.moveTo(35, 18)
        bolt.lineTo(24, 34)
        bolt.lineTo(32, 34)
        bolt.lineTo(29, 46)
        bolt.lineTo(41, 29)
        bolt.lineTo(33, 29)
        bolt.closeSubpath()
        p.setBrush(QBrush(QColor(color)))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawPath(bolt)
    elif name == "recovery":
        p.drawArc(QRectF(12, 12, 40, 40), 40 * 16, 285 * 16)
        p.setBrush(QBrush(QColor(color)))
        p.setPen(Qt.PenStyle.NoPen)
        tri = QPolygonF([QPointF(48, 8), QPointF(56, 19), QPointF(42, 20)])
        p.drawPolygon(tri)
        p.setPen(_pen(color, 3.8))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawRoundedRect(QRectF(24, 24, 16, 16), 3, 3)
    elif name == "capacity":
        p.drawRoundedRect(QRectF(8, 20, 48, 24), 5, 5)
        p.setPen(_pen(color, 3.2))
        for x in (17, 26, 35, 44, 52):
            p.drawLine(QPointF(x, 20), QPointF(x, 29 if x in (26, 44) else 25))
        p.drawLine(QPointF(17, 44), QPointF(17, 40))
        p.drawLine(QPointF(26, 44), QPointF(26, 43))
        p.drawLine(QPointF(35, 44), QPointF(35, 40))
        p.drawLine(QPointF(44, 44), QPointF(44, 43))
    elif name == "plugins":
        p.drawRoundedRect(QRectF(10, 10, 19, 19), 4, 4)
        p.drawRoundedRect(QRectF(35, 10, 19, 19), 4, 4)
        p.drawRoundedRect(QRectF(10, 35, 19, 19), 4, 4)
        p.setBrush(QBrush(QColor(color)))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawEllipse(QPointF(44, 44), 10, 10)
        p.setPen(_pen("#0B111C", 3.2))
        p.drawLine(QPointF(44, 39), QPointF(44, 49))
        p.drawLine(QPointF(39, 44), QPointF(49, 44))
    elif name == "console":
        p.drawRoundedRect(QRectF(8, 11, 48, 42), 7, 7)
        p.setPen(_pen(color, 4.0))
        p.drawLine(QPointF(18, 23), QPointF(27, 31))
        p.drawLine(QPointF(27, 31), QPointF(18, 39))
        p.drawLine(QPointF(34, 40), QPointF(46, 40))
        p.setPen(_pen(color, 3.0))
        p.drawLine(QPointF(16, 18), QPointF(16, 18))
        p.drawLine(QPointF(23, 18), QPointF(23, 18))
    elif name == "about":
        p.drawEllipse(QPointF(32, 32), 20, 20)
        p.setPen(_pen(color, 4.0))
        p.drawLine(QPointF(32, 29), QPointF(32, 43))
        p.setBrush(QBrush(QColor(color)))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawEllipse(QPointF(32, 21), 2.6, 2.6)
    else:
        p.drawEllipse(QPointF(32, 32), 20, 20)
    p.end()
    return image


def _draw_theme_icon(kind: str, color: str) -> QImage:
    image, p = _canvas(64, 64)
    p.setPen(_pen(color, 4.0))
    if kind == "sun":
        p.drawEllipse(QPointF(32, 32), 10, 10)
        for i in range(8):
            angle = math.radians(i * 45)
            x1, y1 = 32 + math.cos(angle) * 18, 32 + math.sin(angle) * 18
            x2, y2 = 32 + math.cos(angle) * 24, 32 + math.sin(angle) * 24
            p.drawLine(QPointF(x1, y1), QPointF(x2, y2))
    else:
        path = QPainterPath()
        path.moveTo(40, 9)
        path.cubicTo(23, 12, 13, 28, 18, 43)
        path.cubicTo(23, 57, 42, 61, 55, 50)
        path.cubicTo(41, 52, 31, 43, 31, 30)
        path.cubicTo(31, 21, 35, 14, 40, 9)
        path.closeSubpath()
        p.setBrush(QBrush(QColor(color)))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawPath(path)
    p.end()
    return image


def _empty_preview() -> QImage:
    image, p = _canvas(320, 220)
    # soft backdrop
    grad = QLinearGradient(0, 0, 320, 220)
    grad.setColorAt(0.0, QColor(76, 132, 232, 34))
    grad.setColorAt(1.0, QColor(76, 132, 232, 6))
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(QBrush(grad))
    p.drawEllipse(QRectF(30, 26, 260, 168))
    # back photo
    p.setPen(QPen(QColor(108, 134, 176, 130), 4))
    p.setBrush(QColor(255, 255, 255, 70))
    p.drawRoundedRect(QRectF(88, 44, 152, 106), 12, 12)
    # front photo
    p.setPen(_pen(ACCENT, 5))
    p.setBrush(QColor(234, 241, 255, 235))
    p.drawRoundedRect(QRectF(68, 66, 152, 106), 14, 14)
    p.setPen(_pen("#9DB9EC", 4.5))
    p.drawEllipse(QPointF(104, 98), 9, 9)
    path = QPainterPath()
    path.moveTo(80, 154)
    path.lineTo(112, 120)
    path.lineTo(138, 144)
    path.lineTo(156, 126)
    path.lineTo(206, 154)
    p.drawPath(path)
    # sparkle
    p.setPen(_pen(ACCENT, 4))
    for cx, cy, r in ((236, 58, 10), (252, 86, 6)):
        p.drawLine(QPointF(cx - r, cy), QPointF(cx + r, cy))
        p.drawLine(QPointF(cx, cy - r), QPointF(cx, cy + r))
    p.end()
    return image


def _empty_batch() -> QImage:
    image, p = _canvas(560, 230)
    grad = QLinearGradient(0, 0, 560, 230)
    grad.setColorAt(0.0, QColor(76, 132, 232, 30))
    grad.setColorAt(1.0, QColor(76, 132, 232, 4))
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(QBrush(grad))
    p.drawEllipse(QRectF(70, 26, 420, 172))
    # dashed drop zone
    pen = QPen(QColor(108, 134, 176, 150), 4, Qt.PenStyle.DashLine)
    pen.setCapStyle(Qt.PenCapStyle.RoundCap)
    p.setPen(pen)
    p.setBrush(QColor(255, 255, 255, 40))
    p.drawRoundedRect(QRectF(176, 42, 208, 138), 20, 20)
    # fanned photos
    for idx, (x, y, rot) in enumerate(((146, 74, -10), (212, 54, 0), (278, 74, 10))):
        p.save()
        p.translate(x + 64, y + 48)
        p.rotate(rot)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(40, 60, 96, 28))
        p.drawRoundedRect(QRectF(-58, -42, 128, 96), 12, 12)
        p.setPen(_pen(ACCENT, 4.5))
        p.setBrush(QColor(247, 250, 255, 245))
        p.drawRoundedRect(QRectF(-64, -48, 128, 96), 12, 12)
        p.setPen(_pen(ACCENT_LIGHT, 4))
        p.drawEllipse(QPointF(-34, -18), 7, 7)
        path = QPainterPath()
        path.moveTo(-52, 30)
        path.lineTo(-20, 0)
        path.lineTo(2, 22)
        path.lineTo(20, 4)
        path.lineTo(52, 30)
        p.drawPath(path)
        p.restore()
    # upload arrow badge
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(QBrush(QColor(ACCENT)))
    p.drawEllipse(QPointF(430, 148), 28, 28)
    p.setPen(_pen("#FFFFFF", 5))
    p.drawLine(QPointF(430, 162), QPointF(430, 134))
    p.drawLine(QPointF(418, 146), QPointF(430, 134))
    p.drawLine(QPointF(442, 146), QPointF(430, 134))
    p.end()
    return image


def _empty_api() -> QImage:
    image, p = _canvas(560, 230)
    grad = QLinearGradient(0, 0, 560, 230)
    grad.setColorAt(0.0, QColor(76, 132, 232, 30))
    grad.setColorAt(1.0, QColor(76, 132, 232, 4))
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(QBrush(grad))
    p.drawEllipse(QRectF(90, 26, 380, 172))
    # cloud/globe
    p.setPen(_pen(ACCENT, 5))
    p.setBrush(QColor(247, 250, 255, 235))
    p.drawEllipse(QPointF(214, 116), 42, 42)
    p.setPen(_pen(ACCENT_LIGHT, 4))
    p.drawEllipse(QPointF(214, 116), 18, 42)
    p.drawLine(QPointF(172, 116), QPointF(256, 116))
    # connection lines
    p.setPen(QPen(QColor(76, 132, 232, 110), 4, Qt.PenStyle.DashLine))
    p.drawLine(QPointF(260, 96), QPointF(336, 72))
    p.drawLine(QPointF(260, 132), QPointF(336, 152))
    # photo tiles
    for x, y in ((336, 48), (352, 126)):
        p.setPen(_pen(ACCENT, 4.5))
        p.setBrush(QColor(247, 250, 255, 245))
        p.drawRoundedRect(QRectF(x, y, 112, 72), 12, 12)
        p.setPen(_pen(ACCENT_LIGHT, 4))
        p.drawEllipse(QPointF(x + 28, y + 22), 6, 6)
        path = QPainterPath()
        path.moveTo(x + 12, y + 58)
        path.lineTo(x + 42, y + 32)
        path.lineTo(x + 62, y + 50)
        path.lineTo(x + 78, y + 38)
        path.lineTo(x + 100, y + 58)
        p.drawPath(path)
    p.end()
    return image


def _chip_placeholder() -> QImage:
    image, p = _canvas(96, 96)
    p.setPen(_pen("#9AAAC2", 5))
    p.setBrush(Qt.BrushStyle.NoBrush)
    p.drawRoundedRect(QRectF(18, 22, 60, 52), 12, 12)
    p.setPen(_pen("#B7C5D9", 5))
    p.drawEllipse(QPointF(36, 40), 6, 6)
    path = QPainterPath()
    path.moveTo(24, 64)
    path.lineTo(42, 46)
    path.lineTo(54, 58)
    path.lineTo(64, 48)
    path.lineTo(74, 62)
    p.drawPath(path)
    p.end()
    return image


def _check_icon() -> QImage:
    image, p = _canvas(48, 48)
    p.setPen(_pen("#FFFFFF", 6.5))
    p.drawLine(QPointF(11, 25), QPointF(20, 34))
    p.drawLine(QPointF(20, 34), QPointF(37, 14))
    p.end()
    return image


def _control_check_glyph(p: QPainter) -> None:
    """在 36×36 画布上绘制白色对勾。"""
    p.setPen(_pen("#FFFFFF", 4.4))
    p.drawLine(QPointF(10.2, 18.6), QPointF(15.6, 24.0))
    p.drawLine(QPointF(15.6, 24.0), QPointF(26.0, 12.8))


def _draw_checkbox_indicator(state: str) -> QImage:
    """生成复选框指示器：off / off_hover / on / on_hover / off_disabled / on_disabled。"""
    image, p = _canvas(36, 36)
    rect = QRectF(2.5, 2.5, 31, 31)
    disabled = state.endswith("_disabled")
    hover = state.endswith("_hover")
    checked = state.startswith("on")
    if checked:
        grad = QLinearGradient(0, 2, 0, 34)
        if disabled:
            grad.setColorAt(0.0, QColor("#BFCADD"))
            grad.setColorAt(1.0, QColor("#AFBDD2"))
            p.setPen(Qt.PenStyle.NoPen)
        elif hover:
            grad.setColorAt(0.0, QColor("#6B96C4"))
            grad.setColorAt(1.0, QColor("#4A79AB"))
            p.setPen(QPen(QColor("#35608E"), 1.2))
        else:
            grad.setColorAt(0.0, QColor("#5B86B5"))
            grad.setColorAt(1.0, QColor("#3F6C9E"))
            p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QBrush(grad))
        p.drawRoundedRect(rect, 8.0, 8.0)
        _control_check_glyph(p)
    else:
        if disabled:
            pen_color, fill = "#C7CBD3", QColor(0, 0, 0, 0)
        elif hover:
            pen_color, fill = "#3F6C9E", QColor(63, 108, 158, 24)
        else:
            pen_color, fill = "#8A909B", QColor(0, 0, 0, 0)
        p.setPen(QPen(QColor(pen_color), 2.6))
        p.setBrush(QBrush(fill))
        p.drawRoundedRect(rect, 8.0, 8.0)
    p.end()
    return image


def _draw_radio_indicator(state: str) -> QImage:
    """生成单选框指示器：off / off_hover / on / on_hover / off_disabled / on_disabled。"""
    image, p = _canvas(36, 36)
    center = QPointF(18.0, 18.0)
    disabled = state.endswith("_disabled")
    hover = state.endswith("_hover")
    checked = state.startswith("on")
    if checked:
        grad = QLinearGradient(0, 3, 0, 33)
        if disabled:
            grad.setColorAt(0.0, QColor("#BFCADD"))
            grad.setColorAt(1.0, QColor("#AFBDD2"))
            ring = QColor("#AFBDD2")
        elif hover:
            grad.setColorAt(0.0, QColor("#6B96C4"))
            grad.setColorAt(1.0, QColor("#4A79AB"))
            ring = QColor("#35608E")
        else:
            grad.setColorAt(0.0, QColor("#5B86B5"))
            grad.setColorAt(1.0, QColor("#3F6C9E"))
            ring = QColor("#3F6C9E")
        p.setPen(QPen(ring, 1.0))
        p.setBrush(QBrush(grad))
        p.drawEllipse(center, 14.2, 14.2)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor("#FFFFFF"))
        p.drawEllipse(center, 5.0, 5.0)
    else:
        if disabled:
            pen_color, fill = "#C7CBD3", QColor(0, 0, 0, 0)
        elif hover:
            pen_color, fill = "#3F6C9E", QColor(63, 108, 158, 24)
        else:
            pen_color, fill = "#8A909B", QColor(0, 0, 0, 0)
        p.setPen(QPen(QColor(pen_color), 2.6))
        p.setBrush(QBrush(fill))
        p.drawEllipse(center, 13.8, 13.8)
    p.end()
    return image


def _chevron_icon(up: bool = False) -> QImage:
    image, p = _canvas(48, 48)
    p.setPen(_pen("#8998AE", 5))
    if up:
        p.drawLine(QPointF(15, 29), QPointF(24, 19))
        p.drawLine(QPointF(24, 19), QPointF(33, 29))
    else:
        p.drawLine(QPointF(15, 19), QPointF(24, 29))
        p.drawLine(QPointF(24, 29), QPointF(33, 19))
    p.end()
    return image


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    names = ["generate", "codegen", "decode", "extract", "blind", "batch", "api", "attack",
             "recovery", "capacity", "plugins", "console", "about"]
    for name in names:
        _save(_draw_nav_icon(name, MUTED), f"nav_{name}.png")
        _save(_draw_nav_icon(name, ACTIVE), f"nav_{name}_active.png")
    _save(_draw_nav_icon("about", ACCENT), "icon_settings.png")
    _save(_draw_theme_icon("sun", "#A9BBD6"), "theme_sun.png")
    _save(_draw_theme_icon("moon", "#A9BBD6"), "theme_moon.png")
    _save(_empty_preview(), "empty_preview.png")
    _save(_empty_batch(), "empty_batch.png")
    _save(_empty_api(), "empty_api.png")
    _save(_chip_placeholder(), "chip_placeholder.png")
    _save(_check_icon(), "check.png")
    for state in ("off", "off_hover", "on", "on_hover", "off_disabled", "on_disabled"):
        _save(_draw_checkbox_indicator(state), f"checkbox_{state}.png")
        _save(_draw_radio_indicator(state), f"radio_{state}.png")
    _save(_chevron_icon(False), "chevron.png")
    _save(_chevron_icon(True), "chevron_up.png")
    # logo / app_icon：使用应用图标生成侧边栏 Logo 与运行时窗口/Dock 图标
    src = PACKAGING / "app_icon.png"
    if src.exists():
        with Image.open(src) as icon:
            icon = icon.convert("RGBA")
            icon.save(OUT / "app_icon.png")
            icon.resize((192, 192), Image.Resampling.LANCZOS).save(OUT / "logo.png")
    print(f"已生成 {len(list(OUT.glob('*.png')))} 个 GUI 图片资源：{OUT}")


if __name__ == "__main__":
    main()
