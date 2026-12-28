"""QcoreScanKit 水印图形界面：通用主题、控件与图片工具。"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Optional

import tkinter as tk
import tkinter.font as tkfont
from tkinter import filedialog, messagebox, ttk

from PIL import Image, ImageTk

from .config import get_active_config

try:  # 拖拽依赖可选：缺失时界面其余功能不受影响
    from tkinterdnd2 import COPY as _DND_COPY
    from tkinterdnd2 import DND_FILES as _DND_FILES
    from tkinterdnd2.TkinterDnD import require as _tkdnd_require
except Exception:  # noqa: BLE001
    _DND_COPY = "copy"
    _DND_FILES = None
    _tkdnd_require = None

# ---------------------------------------------------------------------------
# 主题
# ---------------------------------------------------------------------------

PALETTES = {
    "light": {
        "bg": "#ffffff",
        "panel": "#ffffff",
        "panel_alt": "#eef2f7",
        "sidebar": "#0f172a",
        "sidebar_text": "#f8fafc",
        "sidebar_muted": "#cbd5e1",
        "sidebar_hover": "#1e293b",
        "sidebar_active": "#2563eb",
        "text": "#0f172a",
        "muted": "#475569",
        "accent": "#2563eb",
        "accent_hover": "#1d4ed8",
        "danger": "#dc2626",
        "success": "#15803d",
        "warning": "#b45309",
        "border": "#cbd5e1",
        "entry_bg": "#ffffff",
        "entry_fg": "#0f172a",
        "log_bg": "#0f172a",
        "log_fg": "#e2e8f0",
        "preview_bg": "#f1f5f9",
        "select_bg": "#dbeafe",
    },
    "dark": {
        "bg": "#1f2937",
        "panel": "#1f2937",
        "panel_alt": "#334155",
        "sidebar": "#0b1220",
        "sidebar_text": "#f9fafb",
        "sidebar_muted": "#cbd5e1",
        "sidebar_hover": "#1e293b",
        "sidebar_active": "#2563eb",
        "text": "#f8fafc",
        "muted": "#cbd5e1",
        "accent": "#60a5fa",
        "accent_hover": "#3b82f6",
        "danger": "#f87171",
        "success": "#4ade80",
        "warning": "#fbbf24",
        "border": "#475569",
        "entry_bg": "#0f172a",
        "entry_fg": "#f8fafc",
        "log_bg": "#0b1220",
        "log_fg": "#dbeafe",
        "preview_bg": "#111827",
        "select_bg": "#1e3a5f",
    },
}

CJK_FONT_CANDIDATES = ("PingFang SC", "Microsoft YaHei UI", "Microsoft YaHei",
                       "Noto Sans CJK SC", "WenQuanYi Micro Hei", "Heiti SC")
MONO_FONT_CANDIDATES = ("SF Mono", "Menlo", "Consolas", "DejaVu Sans Mono",
                        "Liberation Mono", "Courier New")


def _pick_font_family(root: tk.Misc, candidates: tuple[str, ...], fallback: str = "TkDefaultFont") -> str:
    try:
        families = set(tkfont.families(root))
    except tk.TclError:
        families = set()
    for name in candidates:
        if name in families:
            return name
    try:
        return tkfont.nametofont(fallback).actual("family")
    except Exception:  # noqa: BLE001
        return "Helvetica"


class ThemeManager:
    """统一管理 ttk 样式、字体与自定义 tk 控件的明/暗主题。"""

    def __init__(self, root: tk.Misc, name: str = "light"):
        self.root = root
        self.name = name if name in PALETTES else "light"
        self._widgets: list[tuple[tk.Misc, str, dict[str, str]]] = []
        self.style = ttk.Style(root)
        self.ui_font = _pick_font_family(root, CJK_FONT_CANDIDATES, "TkDefaultFont")
        self.mono_font = _pick_font_family(root, MONO_FONT_CANDIDATES, "TkFixedFont")
        try:
            self.style.theme_use("clam")
        except tk.TclError:
            pass
        self._configure_named_fonts()
        self.apply()

    def _configure_named_fonts(self) -> None:
        """统一基础字体，避免不同平台默认字号/中文字体不一致。"""
        specs = {
            "TkDefaultFont": (self.ui_font, 12, "normal"),
            "TkTextFont": (self.ui_font, 12, "normal"),
            "TkMenuFont": (self.ui_font, 12, "normal"),
            "TkHeadingFont": (self.ui_font, 12, "bold"),
            "TkCaptionFont": (self.ui_font, 11, "normal"),
            "TkSmallCaptionFont": (self.ui_font, 10, "normal"),
            "TkFixedFont": (self.mono_font, 11, "normal"),
        }
        for name, (family, size, weight) in specs.items():
            try:
                tkfont.nametofont(name, root=self.root).configure(family=family, size=size, weight=weight)
            except Exception:  # noqa: BLE001
                pass

    @property
    def palette(self) -> dict[str, str]:
        return PALETTES[self.name]

    def register(self, widget: tk.Misc, role: str, **extra_colors: str) -> None:
        """登记自定义 tk 控件，主题切换时自动更新颜色。

        role 支持：surface / text / entry / log / preview / sidebar / sidebar_text / canvas。
        """
        self._widgets.append((widget, role, extra_colors))
        self._style_widget(widget, role, extra_colors)

    def _style_widget(self, widget: tk.Misc, role: str, extra_colors: dict[str, str]) -> None:
        p = self.palette
        try:
            if role == "surface":
                widget.configure(bg=p["panel"])
            elif role == "surface_alt":
                widget.configure(bg=p["panel_alt"])
            elif role == "text":
                widget.configure(bg=p["panel"], fg=p["text"],
                                 insertbackground=p["text"],
                                 selectbackground=p["select_bg"])
            elif role == "entry":
                widget.configure(bg=p["entry_bg"], fg=p["entry_fg"],
                                 insertbackground=p["entry_fg"],
                                 highlightbackground=p["border"],
                                 highlightcolor=p["accent"],
                                 selectbackground=p["select_bg"])
            elif role == "log":
                widget.configure(bg=p["log_bg"], fg=p["log_fg"],
                                 insertbackground=p["log_fg"],
                                 selectbackground=p["select_bg"])
            elif role == "preview":
                widget.configure(bg=p["preview_bg"], fg=p["muted"])
            elif role == "sidebar":
                widget.configure(bg=p["sidebar"])
            elif role == "sidebar_text":
                widget.configure(bg=p["sidebar"], fg=p["sidebar_text"])
            elif role == "sidebar_muted":
                widget.configure(bg=p["sidebar"], fg=p["sidebar_muted"])
            elif role == "canvas":
                widget.configure(bg=p["bg"], highlightthickness=0)
        except tk.TclError:
            pass

    def set(self, name: str) -> None:
        if name not in PALETTES:
            return
        self.name = name
        self.apply()

    def toggle(self) -> str:
        self.set("dark" if self.name == "light" else "light")
        return self.name

    def apply(self) -> None:
        p = self.palette
        font = self.ui_font
        mono = self.mono_font
        self.root.configure(bg=p["bg"])
        style = self.style
        style.configure(".", font=(font, 12), background=p["bg"], foreground=p["text"])
        style.configure("TFrame", background=p["bg"])
        style.configure("Page.TFrame", background=p["bg"])
        style.configure("Panel.TFrame", background=p["panel"])
        style.configure("Card.TFrame", background=p["panel"])
        style.configure("Sidebar.TFrame", background=p["sidebar"])
        style.configure("TLabel", background=p["bg"], foreground=p["text"], font=(font, 12))
        style.configure("Panel.TLabel", background=p["panel"], foreground=p["text"], font=(font, 12))
        style.configure("Muted.TLabel", background=p["bg"], foreground=p["muted"], font=(font, 11))
        style.configure("PanelMuted.TLabel", background=p["panel"], foreground=p["muted"], font=(font, 11))
        style.configure("AppTitle.TLabel", background=p["bg"], foreground=p["text"], font=(font, 16, "bold"))
        style.configure("HeaderTitle.TLabel", background=p["bg"], foreground=p["text"], font=(font, 15, "bold"))
        style.configure("HeaderDesc.TLabel", background=p["bg"], foreground=p["muted"], font=(font, 11))
        style.configure("Title.TLabel", background=p["bg"], foreground=p["text"], font=(font, 20, "bold"))
        style.configure("Subtitle.TLabel", background=p["bg"], foreground=p["muted"], font=(font, 12))
        style.configure("Section.TLabel", background=p["bg"], foreground=p["text"], font=(font, 13, "bold"))
        style.configure("PanelSection.TLabel", background=p["panel"], foreground=p["text"], font=(font, 13, "bold"))
        style.configure("Accent.TLabel", background=p["bg"], foreground=p["accent"], font=(font, 12, "bold"))
        style.configure("Success.TLabel", background=p["bg"], foreground=p["success"], font=(font, 11))
        style.configure("Warning.TLabel", background=p["bg"], foreground=p["warning"], font=(font, 11))
        style.configure("Danger.TLabel", background=p["bg"], foreground=p["danger"], font=(font, 11))
        style.configure("Error.TLabel", background=p["bg"], foreground=p["danger"], font=(font, 11))
        style.configure("StatusIdle.TLabel", background=p["bg"], foreground=p["success"], font=(font, 11, "bold"))
        style.configure("StatusBusy.TLabel", background=p["bg"], foreground=p["accent"], font=(font, 11, "bold"))
        style.configure("StatusError.TLabel", background=p["bg"], foreground=p["danger"], font=(font, 11, "bold"))
        style.configure("ResultIdle.TLabel", background=p["bg"], foreground=p["muted"], font=(font, 13, "bold"))
        style.configure("ResultBusy.TLabel", background=p["bg"], foreground=p["accent"], font=(font, 13, "bold"))
        style.configure("ResultSuccess.TLabel", background=p["bg"], foreground=p["success"], font=(font, 13, "bold"))
        style.configure("ResultWarning.TLabel", background=p["bg"], foreground=p["warning"], font=(font, 13, "bold"))
        style.configure("ResultError.TLabel", background=p["bg"], foreground=p["danger"], font=(font, 13, "bold"))
        style.configure("ResultKey.TLabel", background=p["bg"], foreground=p["muted"], font=(font, 11))
        style.configure("ResultValue.TLabel", background=p["bg"], foreground=p["text"], font=(font, 12))
        style.configure("TLabelframe", background=p["panel"], foreground=p["text"],
                        bordercolor=p["border"], lightcolor=p["border"], darkcolor=p["border"],
                        relief="solid", borderwidth=1)
        style.configure("TLabelframe.Label", background=p["panel"], foreground=p["text"],
                        font=(font, 12, "bold"))
        style.configure("TButton", padding=(14, 8), background=p["panel_alt"], foreground=p["text"],
                        bordercolor=p["border"], lightcolor=p["border"], darkcolor=p["border"],
                        focuscolor=p["accent"], font=(font, 12))
        style.map("TButton",
                  background=[("disabled", p["panel_alt"]), ("pressed", p["select_bg"]), ("active", p["select_bg"])],
                  foreground=[("disabled", p["muted"])],
                  bordercolor=[("focus", p["accent"]), ("active", p["accent"])])
        style.configure("Small.TButton", padding=(11, 6), font=(font, 11))
        style.configure("Accent.TButton", padding=(18, 9), background=p["accent"], foreground="#ffffff",
                        bordercolor=p["accent"], lightcolor=p["accent"], darkcolor=p["accent"],
                        focuscolor="#ffffff", font=(font, 12, "bold"))
        style.map("Accent.TButton",
                  background=[("disabled", p["muted"]), ("pressed", p["accent_hover"]),
                              ("active", p["accent_hover"])],
                  foreground=[("disabled", "#ffffff")],
                  bordercolor=[("disabled", p["muted"]), ("active", p["accent_hover"])])
        style.configure("Danger.TButton", padding=(14, 8), background=p["danger"], foreground="#ffffff",
                        bordercolor=p["danger"], lightcolor=p["danger"], darkcolor=p["danger"], font=(font, 12))
        style.map("Danger.TButton", background=[("disabled", p["muted"]), ("active", p["danger"])],
                  foreground=[("disabled", "#ffffff")])
        style.configure("TEntry", fieldbackground=p["entry_bg"], foreground=p["entry_fg"],
                        bordercolor=p["border"], lightcolor=p["border"], darkcolor=p["border"],
                        insertcolor=p["entry_fg"], padding=(8, 7), font=(font, 12))
        style.map("TEntry",
                  fieldbackground=[("readonly", p["panel_alt"]), ("disabled", p["panel_alt"])],
                  foreground=[("disabled", p["muted"])],
                  bordercolor=[("focus", p["accent"])],
                  lightcolor=[("focus", p["accent"])])
        style.configure("TCombobox", fieldbackground=p["entry_bg"], background=p["panel_alt"],
                        foreground=p["entry_fg"], arrowcolor=p["text"], bordercolor=p["border"],
                        lightcolor=p["border"], darkcolor=p["border"], padding=(8, 6), font=(font, 12))
        style.map("TCombobox", fieldbackground=[("readonly", p["entry_bg"]), ("disabled", p["panel_alt"])],
                  foreground=[("disabled", p["muted"])], selectbackground=[("readonly", p["entry_bg"])],
                  selectforeground=[("readonly", p["entry_fg"])],
                  bordercolor=[("focus", p["accent"])])
        try:
            style.configure("TSpinbox", fieldbackground=p["entry_bg"], foreground=p["entry_fg"],
                            arrowcolor=p["text"], bordercolor=p["border"], lightcolor=p["border"],
                            darkcolor=p["border"], padding=(6, 6), font=(font, 12), arrowsize=14)
            style.map("TSpinbox", bordercolor=[("focus", p["accent"])],
                      lightcolor=[("focus", p["accent"])])
        except tk.TclError:
            pass
        self.root.option_add("*TCombobox*Listbox.background", p["entry_bg"])
        self.root.option_add("*TCombobox*Listbox.foreground", p["entry_fg"])
        self.root.option_add("*TCombobox*Listbox.selectBackground", p["accent"])
        self.root.option_add("*TCombobox*Listbox.selectForeground", "#ffffff")
        self.root.option_add("*TCombobox*Listbox.font", (font, 12))
        style.configure("TCheckbutton", background=p["bg"], foreground=p["text"], font=(font, 12),
                        padding=(4, 4), indicatorsize=16)
        style.map("TCheckbutton", background=[("active", p["bg"])], foreground=[("disabled", p["muted"])])
        style.configure("TRadiobutton", background=p["bg"], foreground=p["text"], font=(font, 12),
                        padding=(4, 4), indicatorsize=16)
        style.map("TRadiobutton", background=[("active", p["bg"])], foreground=[("disabled", p["muted"])])
        style.configure("TNotebook", background=p["bg"], bordercolor=p["border"])
        style.configure("TNotebook.Tab", background=p["panel_alt"], foreground=p["muted"],
                        padding=(18, 10), font=(font, 12))
        style.map("TNotebook.Tab",
                  background=[("selected", p["panel"]), ("active", p["select_bg"])],
                  foreground=[("selected", p["accent"])],
                  font=[("selected", (font, 12, "bold"))])
        style.configure("Treeview", background=p["panel"], fieldbackground=p["panel"],
                        foreground=p["text"], bordercolor=p["border"],
                        rowheight=34, font=(font, 11))
        style.map("Treeview", background=[("selected", p["select_bg"])],
                  foreground=[("selected", p["text"])])
        style.configure("Treeview.Heading", background=p["panel_alt"], foreground=p["text"],
                        font=(font, 11, "bold"), padding=(10, 8), relief="flat")
        style.map("Treeview.Heading", background=[("active", p["select_bg"])])
        style.configure("TProgressbar", troughcolor=p["panel_alt"], background=p["accent"],
                        bordercolor=p["border"], lightcolor=p["accent"], darkcolor=p["accent"],
                        thickness=14)
        style.configure("TPanedwindow", background=p["bg"])
        style.configure("TScrollbar", background=p["panel_alt"], troughcolor=p["bg"],
                        bordercolor=p["border"], arrowcolor=p["muted"], arrowsize=14)
        for widget, role, extra in self._widgets:
            try:
                if widget.winfo_exists():
                    self._style_widget(widget, role, extra)
            except tk.TclError:
                pass


# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------

def format_bytes(size: int | float) -> str:
    value = float(size)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024.0 or unit == "GB":
            return f"{int(value)} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024.0
    return f"{size} B"


def middle_ellipsis(text: str, max_chars: int = 64) -> str:
    if max_chars <= 1 or len(text) <= max_chars:
        return text
    left = (max_chars - 1) // 2
    right = max_chars - 1 - left
    return text[:left].rstrip() + "…" + text[-right:].lstrip()


_IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff", ".gif"}


def is_image_path(path: str | Path) -> bool:
    """判断路径是否为支持的图片文件。"""
    try:
        candidate = Path(path)
        return candidate.is_file() and candidate.suffix.lower() in _IMAGE_SUFFIXES
    except OSError:
        return False


def first_image_path(paths) -> Optional[str]:
    """从拖入路径中返回第一张支持的图片文件绝对路径。"""
    for raw in paths or ():
        try:
            candidate = Path(str(raw)).expanduser()
            if is_image_path(candidate):
                return str(candidate.resolve())
        except OSError:
            continue
    return None


# ---------------------------------------------------------------------------
# 通用控件
# ---------------------------------------------------------------------------

def _scrollable_mousewheel_handler(event):
    """全局鼠标滚轮分发：只滚动鼠标指针所在的可滚动容器。"""
    try:
        if hasattr(event, "x_root"):
            widget = event.widget.winfo_containing(event.x_root, event.y_root) or event.widget
        else:
            widget = event.widget
    except Exception:  # noqa: BLE001
        widget = getattr(event, "widget", None)
    current = widget
    while current is not None:
        if isinstance(current, ScrollableFrame):
            if current._vbar_visible:
                if getattr(event, "num", None) == 4:
                    step = -1
                elif getattr(event, "num", None) == 5:
                    step = 1
                else:
                    delta = getattr(event, "delta", 0)
                    step = int(-delta / 120) if abs(delta) >= 120 else (-1 if delta > 0 else 1)
                try:
                    current.canvas.yview_scroll(step, "units")
                except tk.TclError:
                    pass
                return "break"
            return None
        current = getattr(current, "master", None)
    return None


class ScrollableFrame(ttk.Frame):
    """带自动隐藏纵向滚动条的容器，用于内容较多或窗口较小时避免控件被遮挡。

    滚动条槽位始终保留固定宽度，隐藏/显示滚动条不会挤压内容宽度；内容高度变化时
    保持当前滚动位置，避免选中结果或图片预览刷新时整页左右/上下抖动。
    """

    _GUTTER_WIDTH = 16

    def __init__(self, parent, theme: ThemeManager, padding: int = 20, **kwargs):
        super().__init__(parent, **kwargs)
        self.theme = theme
        self.columnconfigure(0, weight=1)
        self.rowconfigure(0, weight=1)
        self.canvas = tk.Canvas(self, highlightthickness=0, bd=0)
        self.theme.register(self.canvas, "canvas")
        # 固定宽度槽位：内部滚动条隐藏时也不改变 canvas 宽度。
        self.vbar_holder = ttk.Frame(self, width=self._GUTTER_WIDTH)
        self.vbar_holder.grid(row=0, column=1, sticky="ns")
        self.vbar_holder.grid_propagate(False)
        self.vbar_holder.pack_propagate(False)
        self.vbar = ttk.Scrollbar(self.vbar_holder, orient="vertical", command=self.canvas.yview)
        self.canvas.configure(yscrollcommand=self.vbar.set)
        self.canvas.grid(row=0, column=0, sticky="nsew")
        self._vbar_visible = False
        self._content_height = 0
        self.inner = ttk.Frame(self.canvas, padding=padding)
        self._window = self.canvas.create_window((0, 0), window=self.inner, anchor="nw")
        self.inner.bind("<Configure>", self._on_inner_configure)
        self.canvas.bind("<Configure>", self._on_canvas_configure)
        self._bind_global_mousewheel()

    @staticmethod
    def _bind_global_mousewheel():
        root = tk._default_root
        if root is None:
            return
        if getattr(root, "_qcore_scroll_bound", False):
            return
        root._qcore_scroll_bound = True  # type: ignore[attr-defined]
        root.bind_all("<MouseWheel>", _scrollable_mousewheel_handler, add="+")
        root.bind_all("<Button-4>", _scrollable_mousewheel_handler, add="+")
        root.bind_all("<Button-5>", _scrollable_mousewheel_handler, add="+")

    def _update_scrollbar(self):
        bbox = self.canvas.bbox("all")
        content_height = (bbox[3] - bbox[1]) if bbox else 0
        try:
            canvas_height = self.canvas.winfo_height()
        except tk.TclError:
            canvas_height = 0
        needed = canvas_height > 0 and content_height > canvas_height + 1
        if needed and not self._vbar_visible:
            self.vbar.pack(fill="both", expand=True)
            self._vbar_visible = True
        elif not needed and self._vbar_visible:
            self.vbar.pack_forget()
            self._vbar_visible = False

    def _apply_scrollregion(self):
        bbox = self.canvas.bbox("all")
        new_height = (bbox[3] - bbox[1]) if bbox else 0
        try:
            top_px = max(0.0, float(self.canvas.canvasy(0)))
        except tk.TclError:
            top_px = 0.0
        self.canvas.configure(scrollregion=bbox)
        if new_height > 0 and self._content_height > 0 and new_height != self._content_height:
            try:
                canvas_height = self.canvas.winfo_height()
                max_top = max(0.0, new_height - max(canvas_height, 1))
                top_px = min(top_px, max_top)
                self.canvas.yview_moveto(top_px / new_height)
            except tk.TclError:
                pass
        self._content_height = new_height
        self._update_scrollbar()

    def _on_inner_configure(self, _event=None):
        self._apply_scrollregion()

    def _on_canvas_configure(self, event):
        self.canvas.itemconfigure(self._window, width=event.width)
        self._apply_scrollregion()

    def ensure_visible(self, widget, margin: int = 12) -> bool:
        """把内部控件滚动到可视区域内；任务完成后用于自动露出结果面板。

        @param widget 需要显露的内部控件（应为 ``inner`` 的后代）。
        @param margin 目标位置与视口边缘保留的间距（像素）。
        @return 发生滚动返回 True；已可见、无需滚动或无法计算时返回 False。
        """
        try:
            self.update_idletasks()
            bbox = self.canvas.bbox("all")
            content_height = (bbox[3] - bbox[1]) if bbox else 0
            view_height = self.canvas.winfo_height()
            if content_height <= 0 or view_height <= 0:
                return False
            widget_top = widget.winfo_rooty() - self.inner.winfo_rooty()
            widget_height = max(widget.winfo_height(), 1)
            widget_bottom = widget_top + widget_height
            current_top = float(self.canvas.canvasy(0))
            current_bottom = current_top + view_height
            if widget_top >= current_top + margin and widget_bottom <= current_bottom - margin:
                return False
            effective_margin = min(margin, max(0, view_height // 8))
            if widget_height <= view_height - effective_margin * 2:
                if widget_bottom > current_bottom - effective_margin:
                    target_top = widget_bottom + effective_margin - view_height
                else:
                    target_top = widget_top - effective_margin
            else:
                # 面板本身高于视口时优先露出标题与结果顶部。
                target_top = widget_top - effective_margin
            max_top = max(0.0, content_height - view_height)
            target_top = max(0.0, min(float(target_top), max_top))
            if abs(target_top - current_top) < 1.0:
                return False
            self.canvas.yview_moveto(target_top / content_height)
            self._update_scrollbar()
            return True
        except tk.TclError:
            return False


def enable_drag_drop(root: tk.Misc) -> bool:
    """在当前 Tk 根窗口启用 tkdnd 文件拖拽；缺少依赖或平台不支持时返回 False。"""
    if _DND_FILES is None or _tkdnd_require is None:
        return False
    try:
        if not getattr(root, "_qcore_dnd_ready", False):
            _tkdnd_require(root)
            setattr(root, "_qcore_dnd_ready", True)
        return True
    except Exception:  # noqa: BLE001
        return False


def parse_drop_paths(widget: Optional[tk.Misc], data) -> list[str]:
    """解析 tkdnd 拖拽数据为本地绝对路径列表，兼容空格、花括号列表与 file:// URI。"""
    raw = str(data or "").strip()
    if not raw:
        return []

    def _clean(token: str) -> str:
        token = token.strip()
        if token.startswith("{") and token.endswith("}"):
            token = token[1:-1].strip()
        if token.startswith("file://"):
            from urllib.parse import unquote, urlparse
            parsed = urlparse(token)
            token = unquote(parsed.path)
            if sys.platform.startswith("win") and re.match(r"^/[A-Za-z]:", token):
                token = token[1:]
        return str(Path(token).expanduser())

    multi_braced = raw.startswith("{") and "} {" in raw
    if not multi_braced:
        single = _clean(raw)
        if single and Path(single).exists():
            return [single]
    parts: list[str] = []
    try:
        tcl = widget.tk if widget is not None else tk.Tcl()
        parts = list(tcl.splitlist(raw))
    except Exception:  # noqa: BLE001
        parts = []
    if not parts:
        parts = [part for part in raw.splitlines() if part.strip()]
    result: list[str] = []
    seen: set[str] = set()
    for part in parts:
        path = _clean(part)
        if path and path not in seen:
            seen.add(path)
            result.append(path)
    return result


def enable_file_drop(widget: tk.Misc, on_drop: Callable[[list[str]], None],
                     on_enter: Optional[Callable[[], None]] = None,
                     on_leave: Optional[Callable[[], None]] = None) -> bool:
    """把单个控件注册为文件/目录拖放目标（重复调用安全）。"""
    if _DND_FILES is None or not hasattr(widget, "drop_target_register"):
        return False
    if getattr(widget, "_qcore_drop_bound", False):
        return True
    try:
        widget.drop_target_register(_DND_FILES)

        def _drop(event):
            paths = parse_drop_paths(widget, getattr(event, "data", ""))
            if paths:
                try:
                    on_drop(paths)
                except Exception:  # noqa: BLE001
                    pass
            return getattr(event, "action", None) or (_DND_COPY or "copy")

        def _enter(event):
            if on_enter is not None:
                try:
                    on_enter()
                except Exception:  # noqa: BLE001
                    pass
            return getattr(event, "action", None)

        def _leave(event):
            if on_leave is not None:
                try:
                    on_leave()
                except Exception:  # noqa: BLE001
                    pass
            return getattr(event, "action", None)

        widget.dnd_bind("<<Drop>>", _drop)
        widget.dnd_bind("<<DropEnter>>", _enter)
        widget.dnd_bind("<<DropLeave>>", _leave)
        setattr(widget, "_qcore_drop_bound", True)
        return True
    except Exception:  # noqa: BLE001
        return False


def enable_file_drop_tree(root_widget: tk.Misc, on_drop: Callable[[list[str]], None],
                          on_enter: Optional[Callable[[], None]] = None,
                          on_leave: Optional[Callable[[], None]] = None,
                          recursive: bool = True) -> int:
    """为控件及其子控件统一注册拖放目标，返回成功注册数量。"""
    count = 0
    stack = [root_widget]
    while stack:
        widget = stack.pop()
        if enable_file_drop(widget, on_drop, on_enter=on_enter, on_leave=on_leave):
            count += 1
        if recursive:
            try:
                stack.extend(widget.winfo_children())
            except tk.TclError:
                pass
    return count


class ImagePreview(ttk.Frame):
    """带尺寸/格式信息的图片预览控件（固定预览框尺寸，切换图片时不抖动布局）。"""

    def __init__(self, parent, theme: ThemeManager, max_size: tuple[int, int] = (380, 300),
                 empty_text: str = ""):
        super().__init__(parent)
        self.theme = theme
        self.max_size = max_size
        self.empty_text = empty_text or "未选择图片\n\n点击“选择图片…”后在此预览"
        # 固定高度：空状态、不同宽高比的图片、清除预览都不改变占用高度。
        self.holder = ttk.Frame(self, height=max_size[1])
        self.holder.pack(fill="x")
        self.holder.pack_propagate(False)
        self.label = tk.Label(self.holder, text=self.empty_text,
                              width=1, height=1, bd=1, relief="solid", justify="center")
        self.theme.register(self.label, "preview")
        self.label.pack(fill="both", expand=True)
        self.info_holder = ttk.Frame(self, height=30)
        self.info_holder.pack(fill="x", pady=(4, 0))
        self.info_holder.pack_propagate(False)
        self.info_var = tk.StringVar(value="")
        self.info_label = ttk.Label(self.info_holder, textvariable=self.info_var, style="Muted.TLabel",
                                    wraplength=320, justify="left", anchor="w")
        self.info_label.pack(fill="both", expand=True)
        self._photo = None
        self.image: Optional[Image.Image] = None

    def set_image(self, source) -> None:
        try:
            if source is None:
                self.clear()
                return
            file_info = ""
            if isinstance(source, Image.Image):
                img = source.copy()
            else:
                path = Path(str(source))
                with Image.open(str(path)) as handle:
                    handle.load()
                    img = handle.copy()
                parts = []
                if path.suffix:
                    parts.append(path.suffix.lstrip(".").upper())
                try:
                    if path.exists():
                        parts.append(format_bytes(path.stat().st_size))
                except OSError:
                    pass
                file_info = (" · " + " · ".join(parts)) if parts else ""
            original = img.size
            if img.mode == "RGBA":
                bg_color = (31, 41, 55) if self.theme.name == "dark" else (238, 242, 247)
                bg = Image.new("RGB", img.size, bg_color)
                bg.paste(img, mask=img.split()[3])
                show = bg
            elif img.mode not in ("RGB", "L"):
                show = img.convert("RGB")
            else:
                show = img
            avail_w = self.holder.winfo_width()
            max_w = self.max_size[0]
            if avail_w > 40:
                max_w = min(max_w, avail_w - 4)
            ratio = min(max_w / max(show.width, 1),
                        self.max_size[1] / max(show.height, 1), 1.0)
            size = (max(1, int(show.width * ratio)), max(1, int(show.height * ratio)))
            resample = getattr(Image.Resampling, "LANCZOS", Image.LANCZOS) if hasattr(Image, "Resampling") else Image.LANCZOS
            thumb = show.resize(size, resample)
            self._photo = ImageTk.PhotoImage(thumb)
            self.label.configure(image=self._photo, text="")
            self.image = img
            self.info_var.set(f"{original[0]} × {original[1]} 像素 · 模式 {img.mode}{file_info}")
        except Exception as exc:  # noqa: BLE001
            self.clear()
            self.info_var.set(f"预览失败：{exc}")

    def clear(self) -> None:
        self._photo = None
        self.image = None
        self.label.configure(image="", text=self.empty_text)
        self.info_var.set("")


class PathPicker(ttk.Frame):
    """带浏览按钮、校验提示与最近目录记忆的路径输入行。"""

    def __init__(self, parent, theme: ThemeManager, label: str, mode: str = "open",
                 filetypes: Optional[list[tuple[str, str]]] = None,
                 on_change: Optional[Callable[[str], None]] = None,
                 placeholder: str = ""):
        super().__init__(parent)
        self.theme = theme
        self.mode = mode
        self.filetypes = filetypes or [("图片文件", "*.png *.jpg *.jpeg *.bmp *.tif *.tiff *.webp *.heic"), ("所有文件", "*.*")]
        self.on_change = on_change
        self.var = tk.StringVar()
        self.row = ttk.Frame(self)
        self.row.pack(fill="x")
        self.label = ttk.Label(self.row, text=label, width=10)
        self.label.pack(side="left")
        self.entry = ttk.Entry(self.row, textvariable=self.var)
        self.entry.pack(side="left", fill="x", expand=True, padx=(4, 6))
        self.entry.bind("<FocusOut>", self._on_focus_out)
        self.entry.bind("<Return>", self._on_focus_out)
        self.btn = ttk.Button(self.row, text="浏览…", command=self.browse, width=6)
        self.btn.pack(side="left")
        self.hint_var = tk.StringVar(value="")
        self.hint_label = ttk.Label(self, textvariable=self.hint_var, style="Muted.TLabel",
                                    wraplength=520, justify="left")
        # 始终占位，避免输入路径时校验提示出现/消失导致整页上下抖动。
        self.hint_label.pack(anchor="w", pady=(3, 0))
        self._hint_packed = True
        self.placeholder = placeholder
        self.var.trace_add("write", lambda *_: self._notify())

    def _notify(self, event=None, from_user: bool = False):
        self.clear_error()
        if self.on_change:
            self.on_change(self.var.get().strip())

    def _on_focus_out(self, _event=None):
        path_text = self.var.get().strip()
        if not path_text:
            return
        # 先触发外部变更回调，再进行焦点离开时的校验，避免校验提示被 _notify 清掉
        self._notify(from_user=True)
        try:
            path = Path(path_text).expanduser()
            if path.exists():
                config = get_active_config()
                kind = "dir" if self.mode == "dir" else ("save" if self.mode == "save" else "image")
                target = path if path.is_dir() else path.parent
                config.push_recent_dir(target, kind)
            if path.is_file() and self.mode == "open" and not path.suffix:
                self.set_error("请选择带扩展名的图片文件")
        except OSError:
            pass

    def _initial_dir(self) -> Optional[str]:
        current = self.var.get().strip()
        if current:
            path = Path(current).expanduser()
            if path.is_dir() and path.exists():
                return str(path)
            if path.parent.exists():
                return str(path.parent)
        config = get_active_config()
        kind = "dir" if self.mode == "dir" else ("save" if self.mode == "save" else "image")
        recent = config.recent_dir(kind)
        if recent:
            return recent
        return None

    def browse(self):
        initial = self._initial_dir()
        if self.mode == "open":
            path = filedialog.askopenfilename(parent=self, title="选择图片", initialdir=initial, filetypes=self.filetypes)
        elif self.mode == "open_multi":
            paths = filedialog.askopenfilenames(parent=self, title="选择图片", initialdir=initial, filetypes=self.filetypes)
            path = "\n".join(paths) if paths else ""
        elif self.mode == "dir":
            path = filedialog.askdirectory(parent=self, title="选择目录", initialdir=initial)
        else:
            path = filedialog.asksaveasfilename(parent=self, title="保存为", initialdir=initial, filetypes=self.filetypes)
        if path:
            self.set(path)
            config = get_active_config()
            kind = "dir" if self.mode == "dir" else ("save" if self.mode == "save" else "image")
            chosen = Path(path).expanduser()
            config.push_recent_dir(chosen if self.mode == "dir" else chosen.parent, kind)

    def get(self) -> str:
        return self.var.get().strip()

    def set(self, value: str) -> None:
        self.clear_error()
        # var.set 会触发 trace -> _notify，避免重复回调 on_change
        self.var.set(value)
        if getattr(self, "var", None) is None:  # pragma: no cover
            self._notify()

    def set_error(self, message: str) -> None:
        self.hint_var.set(message)
        self.hint_label.configure(style="Error.TLabel")

    def set_hint(self, message: str) -> None:
        if not message:
            self.clear_error()
            return
        self.hint_var.set(message)
        self.hint_label.configure(style="Muted.TLabel")

    def clear_error(self) -> None:
        self.hint_var.set("")
        self.hint_label.configure(style="Muted.TLabel")

    def focus_entry(self) -> None:
        try:
            self.entry.focus_set()
        except tk.TclError:
            pass


def make_text(parent, theme: ThemeManager, height: int = 8, log: bool = False, wrap: str = "word") -> tk.Text:
    """创建已登记主题的 Text 控件。"""
    text = tk.Text(parent, height=height, width=20, wrap=wrap, bd=1, relief="solid", padx=10, pady=8,
                   spacing1=2, spacing2=2,
                   font=(theme.mono_font, 11) if log else (theme.ui_font, 12))
    theme.register(text, "log" if log else "text")
    return text


def parse_key_values(text: str) -> list[tuple[str, str]]:
    """把“字段：值”多行文本拆成 (字段, 值) 列表；无字段的行作为 ("", 整行) 保留。"""
    pairs: list[tuple[str, str]] = []
    for raw in (text or "").splitlines():
        line = raw.strip()
        if not line:
            continue
        segments = [seg.strip() for seg in re.split(r"\s{4,}", line) if seg.strip()]
        matched = False
        for seg in segments:
            if "：" in seg:
                key, value = seg.split("：", 1)
                pairs.append((key.strip(), value.strip()))
                matched = True
            elif re.match(r"^[A-Za-z_][\w.]*\s*[=:]", seg):
                key, value = re.split(r"\s*[=:]\s*", seg, maxsplit=1)
                pairs.append((key.strip(), value.strip()))
                matched = True
        if not matched:
            pairs.append(("", line))
    return pairs


class ResultPanel(ttk.Frame):
    """统一的结果输出区：状态徽标 + 备注 + 主结果文本 + 字段明细 + 下一步提示。

    - 主结果（text）：最关键的输出，例如提取到的文本、输出文件路径，等宽字体可直接选中复制；
    - 明细（set_details）：以“字段 / 值”两列展示算法、置信度、耗时等技术信息；
    - 提示（hint）：成功时给出下一步建议，失败时给出排查方向。
    """

    _STATUS = {
        "idle": ("○", "ResultIdle.TLabel", "Muted.TLabel", "尚未执行"),
        "busy": ("●", "ResultBusy.TLabel", "Muted.TLabel", "处理中…"),
        "success": ("●", "ResultSuccess.TLabel", "Success.TLabel", "成功"),
        "warning": ("●", "ResultWarning.TLabel", "Warning.TLabel", "已完成，需注意"),
        "error": ("●", "ResultError.TLabel", "Error.TLabel", "失败"),
    }

    def __init__(self, parent, theme: ThemeManager, height: int = 8, placeholder: str = "",
                 copy_text: str = "复制结果", show_copy: bool = True,
                 hint_var: Optional[tk.StringVar] = None):
        super().__init__(parent)
        self.theme = theme
        self._kind = "idle"
        self._pairs: list[tuple[str, str]] = []
        self._value_labels: list[ttk.Label] = []

        header = ttk.Frame(self)
        header.pack(fill="x")
        self.status_var = tk.StringVar()
        self.status_label = ttk.Label(header, textvariable=self.status_var, style="ResultIdle.TLabel")
        self.status_label.pack(side="left")
        self.note_var = tk.StringVar(value="")
        ttk.Label(header, textvariable=self.note_var, style="Muted.TLabel").pack(side="left", padx=(10, 2))
        self.copy_btn = None
        if show_copy:
            self.copy_btn = ttk.Button(header, text=copy_text, style="Small.TButton", command=self.copy)
            self.copy_btn.pack(side="right")

        self.text = make_text(self, theme, height=height)
        self.text.pack(fill="both", expand=True, pady=(6, 0))
        if placeholder:
            self.text.insert("1.0", placeholder)

        # 固定行数的只读样式明细区：字段数量/值换行变化不会改变结果面板高度。
        self._details_holder = ttk.Frame(self)
        self._details_holder.pack(fill="x", pady=(6, 0))
        self._details_holder.columnconfigure(0, weight=1)
        self._details_holder.rowconfigure(0, weight=1)
        self.details_text = tk.Text(self._details_holder, height=7, width=20, wrap="word",
                                    bd=1, relief="solid", padx=8, pady=5, spacing1=1,
                                    spacing2=1, font=(theme.ui_font, 11))
        theme.register(self.details_text, "text")
        self.details_text.grid(row=0, column=0, sticky="nsew")
        self._details_scroll = ttk.Scrollbar(self._details_holder, orient="vertical",
                                             command=self.details_text.yview)
        self._details_scroll.grid(row=0, column=1, sticky="ns")
        self.details_text.configure(yscrollcommand=self._details_scroll.set)
        for seq in ("<MouseWheel>", "<Button-4>", "<Button-5>"):
            self.details_text.bind(seq, self._on_details_wheel, add="+")
        self._details = self.details_text  # 兼容旧属性引用

        self.hint_var = hint_var if hint_var is not None else tk.StringVar(value="")
        # 提示区固定高度（约 3 行），不同长度提示不会把下方控件顶来顶去。
        self._hint_holder = ttk.Frame(self, height=64)
        self._hint_holder.pack(fill="x", pady=(6, 0))
        self._hint_holder.pack_propagate(False)
        self.hint_label = ttk.Label(self._hint_holder, textvariable=self.hint_var, style="Muted.TLabel",
                                    wraplength=520, justify="left", anchor="nw")
        self.hint_label.pack(fill="both", expand=True)
        self.bind("<Configure>", self._on_configure)
        self.set_status("idle")

    def _on_details_wheel(self, event):
        try:
            first, last = self.details_text.yview()
        except tk.TclError:
            return None
        if first <= 0.0 and last >= 1.0:
            return None  # 无溢出时把滚轮交回外层页面滚动
        if getattr(event, "num", None) == 4:
            step = -1
        elif getattr(event, "num", None) == 5:
            step = 1
        else:
            step = -1 if getattr(event, "delta", 0) > 0 else 1
        try:
            self.details_text.yview_scroll(step, "units")
        except tk.TclError:
            pass
        return "break"

    def _on_configure(self, event) -> None:
        width = max(200, int(event.width) - 8)
        self.hint_label.configure(wraplength=width)

    # ------------------------------------------------------------------ 状态
    def set_status(self, kind: str, title: str = "") -> None:
        """设置状态徽标；kind 取 idle / busy / success / warning / error。"""
        glyph, style, hint_style, default_title = self._STATUS.get(kind, self._STATUS["idle"])
        self._kind = kind if kind in self._STATUS else "idle"
        self.status_var.set(f"{glyph} {title or default_title}")
        self.status_label.configure(style=style)
        self.hint_label.configure(style=hint_style)

    @property
    def kind(self) -> str:
        return self._kind

    def set_note(self, note: str) -> None:
        """状态右侧的补充说明（例如耗时）。"""
        self.note_var.set(note or "")

    # ------------------------------------------------------------------ 内容
    def set_result(self, text: str, empty_placeholder: str = "") -> None:
        """设置主结果文本；为空时显示 empty_placeholder。"""
        self.text.delete("1.0", "end")
        value = (text or "").strip()
        self.text.insert("1.0", value if value else empty_placeholder)

    def set_details(self, pairs) -> None:
        """把字段明细写入固定高度的明细区；内容过多时可在明细区内滚动。"""
        normalized = [(str(k).strip(), str(v)) for k, v in (pairs or []) if str(v).strip()]
        self._pairs = normalized
        self._value_labels = []
        lines = [f"{key}：{value}" if key else value for key, value in normalized]
        try:
            self.details_text.delete("1.0", "end")
            if lines:
                self.details_text.insert("1.0", "\n".join(lines))
            self.details_text.yview_moveto(0)
        except tk.TclError:
            pass

    def set_hint(self, text: str) -> None:
        self.hint_var.set(text or "")

    def show_text_report(self, text: str, status: Optional[str] = None, title: str = "") -> None:
        """兼容旧的整段文本输出：自动拆成字段明细与主结果，并推断状态。"""
        pairs = parse_key_values(text)
        main = [v for k, v in pairs if not k]
        details = [(k, v) for k, v in pairs if k]
        self.set_result("\n".join(main))
        self.set_details(details)
        values = " ".join(v for _, v in pairs)
        if status is None:
            status = "error" if "失败" in values or "异常" in values else (
                "warning" if "未检测" in values or "未检出" in values else "success")
        self.set_status(status, title)

    def summary(self) -> str:
        """生成可复制的纯文本摘要。"""
        parts = [self.status_var.get().strip()]
        if self.note_var.get().strip():
            parts[0] += f" · {self.note_var.get().strip()}"
        main = self.text.get("1.0", "end-1c").strip()
        if main:
            parts.append(main)
        if self._pairs:
            parts.append("\n".join(f"{k}：{v}" if k else v for k, v in self._pairs))
        hint = self.hint_var.get().strip()
        if hint:
            parts.append(hint)
        return "\n".join(parts)

    def copy(self) -> None:
        copy_to_clipboard(self, self.summary())
        owner = self
        while owner is not None:
            if hasattr(owner, "toast") and callable(getattr(owner, "toast")):
                owner.toast("已复制结果", kind="success")
                break
            owner = getattr(owner, "master", None)


def save_image_smart(image: Image.Image, path: str, quality: float = 0.92) -> str:
    """按扩展名保存图片；JPEG 自动转 RGB 并设置质量。"""
    target = Path(path)
    if target.parent and not target.parent.exists():
        target.parent.mkdir(parents=True, exist_ok=True)
    suffix = target.suffix.lower()
    if suffix in (".jpg", ".jpeg"):
        image.convert("RGB").save(target, format="JPEG", quality=int(round(quality * 100)))
    elif suffix == ".webp":
        image.save(target, format="WEBP", quality=int(round(quality * 100)))
    else:
        image.save(target)
    return str(target)


def open_path_external(path: Path) -> None:
    """使用系统文件管理器或默认程序打开目录/文件。"""
    target = str(path)
    try:
        if sys.platform == "darwin":
            subprocess.Popen(["open", target])
        elif sys.platform.startswith("win"):
            os.startfile(target)  # type: ignore[attr-defined]
        else:
            subprocess.Popen(["xdg-open", target])
    except Exception:  # noqa: BLE001
        pass


def reveal_path_external(path: Path) -> None:
    """在系统文件管理器中显示并选中指定文件；失败时退化为打开所在目录。"""
    target = str(path)
    try:
        if sys.platform == "darwin":
            subprocess.Popen(["open", "-R", target])
        elif sys.platform.startswith("win"):
            subprocess.Popen(["explorer", "/select,", target])
        else:
            open_path_external(Path(path).parent)
    except Exception:  # noqa: BLE001
        open_path_external(Path(path).parent)


def parse_float(text: str, name: str, parent=None) -> float:
    try:
        return float(text)
    except Exception as exc:  # noqa: BLE001
        raise ValueError(f"{name} 必须是数字：{text!r}") from exc


def parse_int(text: str, name: str) -> int:
    try:
        return int(str(text).strip())
    except Exception as exc:  # noqa: BLE001
        raise ValueError(f"{name} 必须是整数：{text!r}") from exc


def parse_size(text: str, name: str = "尺寸") -> tuple[int, int]:
    raw = str(text).lower().replace("×", "x").replace(",", "x").strip()
    parts = [p for p in raw.split("x") if p.strip()]
    if len(parts) != 2:
        raise ValueError(f"{name}格式应为 宽x高，例如 600x600")
    return parse_int(parts[0], "宽度"), parse_int(parts[1], "高度")


def copy_to_clipboard(root: tk.Misc, text: str) -> None:
    root.clipboard_clear()
    root.clipboard_append(text)
    root.update_idletasks()


def show_error(parent, title: str, exc: Exception) -> None:
    messagebox.showerror(title, str(exc), parent=parent)


def q(text: str) -> str:
    """生成安全的 Python 字符串字面量。"""
    return repr(text)


class BaseTab(ttk.Frame):
    """所有功能页签的基类。"""

    title: str = ""
    primary_action: Optional[Callable[[], None]] = None

    def __init__(self, parent, app):
        super().__init__(parent)
        self.app = app
        self.theme: ThemeManager = app.theme
        self.config = getattr(app, "config", None)
        self.build()

    def build(self) -> None:  # pragma: no cover - 子类实现
        raise NotImplementedError

    def log(self, message: str) -> None:
        self.app.log(message)

    def toast(self, message: str, kind: str = "info", duration: int = 2600) -> None:
        self.app.show_toast(message, kind=kind, duration=duration)

    def run_task(self, title: str, func, on_success=None, on_error=None, cancelable: bool = False):
        return self.app.run_task(title, func, on_success=on_success, on_error=on_error, cancelable=cancelable)

    def reveal_widget(self, widget, margin: int = 12) -> None:
        """在布局稳定后把控件滚动到当前页签的可视区域。"""
        def _reveal():
            current = widget
            while current is not None:
                if isinstance(current, ScrollableFrame):
                    current.ensure_visible(widget, margin=margin)
                    return
                current = getattr(current, "master", None)
        try:
            self.after_idle(_reveal)
        except tk.TclError:
            pass

    def run_primary(self) -> bool:
        if callable(self.primary_action):
            self.primary_action()
            return True
        return False

    def focus_primary_path(self) -> bool:
        return False

    def on_drop_paths(self, paths: list[str]) -> bool:
        """处理拖入窗口的文件/目录路径；支持拖拽的页签覆盖此方法。"""
        return False
