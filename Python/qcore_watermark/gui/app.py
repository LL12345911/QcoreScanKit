"""Qcore 工具集 PySide6 图形界面主窗口。"""

from __future__ import annotations

import argparse
import ctypes
import sys
import threading
import time
import traceback
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Optional

from PySide6.QtCore import (
    QBuffer, QByteArray, QEvent, QIODevice, QObject, QPoint, QRect, QRectF, Qt, QThread, QTimer, Signal, QSize,
)
from PySide6.QtGui import (
    QColor, QCursor, QFont, QFontMetrics, QIcon, QImage, QKeySequence, QPainter, QShortcut,
)
from PySide6.QtWidgets import (
    QApplication, QFrame, QHBoxLayout, QLabel, QMainWindow, QPlainTextEdit,
    QProgressBar, QPushButton, QScrollArea, QSplitter, QStackedWidget, QVBoxLayout, QWidget,
)

from .common import (
    BaseTab, CurrentImageChip, ThemeManager, ToastLabel, asset_icon, asset_path, asset_pixmap,
    copy_to_clipboard, first_image_path, is_image_path, nav_icon, open_path_external,
    set_active, tinted_icon, tinted_pixmap,
)
from .config import (
    DEFAULT_MIN_WINDOW_HEIGHT, DEFAULT_MIN_WINDOW_WIDTH, GuiConfig, MIN_WINDOW_HEIGHT_RANGE,
    MIN_WINDOW_WIDTH_RANGE, normalize_window_min_size, resolve_window_max_size, set_active_config,
)
from .plugins import PluginManager

BUILTIN_TABS = [
    ("generate", "生成水印", "将隐藏水印嵌入默认载体或已有图片，并可复制 Python/CLI 代码"),
    ("codegen", "码生成", "生成二维码（花式样式编辑器）、一维码、Data Matrix、PDF417、Aztec、MaxiCode 与水印码"),
    ("decode", "扫码识别", "识别图片中的 QR、一维码、Data Matrix、PDF417、Aztec 与 MaxiCode"),
    ("extract", "提取水印", "自动 / 仅盲水印 / 仅 DCT 提取隐藏水印并保存结果"),
    ("blind", "盲水印 / 自由水印", "固定帧盲水印、自由文本/比特流/水印图片"),
    ("text", "文本水印", "使用不可见零宽字符在纯文本中嵌入与提取盲水印"),
    ("subtitle", "字幕移除", "按区域掩码修复移除图片/视频中的硬字幕或局部遮挡文字"),
    ("batch", "批量处理", "批量提取或生成水印，支持目录递归、进度取消与导出"),
    ("api", "接口批量提取", "请求接口自动遍历分页，或粘贴 URL 文本批量提取水印"),
    ("attack", "攻击模拟", "模拟裁剪、缩放、旋转、遮挡、噪声等攻击并验证提取"),
    ("recovery", "几何恢复", "无原图裁剪自动恢复、旋转/透视恢复与模板裁剪检测"),
    ("capacity", "容量与 JSON", "按像素尺寸计算容量并规范化/裁剪上传元数据 JSON"),
    ("plugins", "插件中心", "管理插件目录、自定义工具/页签/钩子与示例插件"),
    ("console", "脚本控制台", "内置核心模块命名空间的 Python 脚本执行环境"),
    ("settings", "设置", "界面主题、窗口尺寸、默认输出目录、更新与维护"),
    ("about", "关于", "版本信息、功能概览、运行环境与插件开发说明"),
]

SIDEBAR_DEFAULT_WIDTH = 244
SIDEBAR_MIN_WIDTH = 200
SIDEBAR_MAX_WIDTH = 420
SIDEBAR_MAIN_MIN_WIDTH = 360

# 原生标题栏控件尺寸与留白（点）。
NATIVE_TITLEBAR_MARGIN = 16.0
NATIVE_TITLEBAR_RIGHT_CONTENT_WIDTH = 286.0
NATIVE_TITLEBAR_RIGHT_WIDTH = 302.0
NATIVE_TITLEBAR_BUTTON_WIDTH = 30.0

# 导航分组顺序及组内页签顺序（独立于 BUILTIN_TABS 的注册顺序与快捷键序号）。
NAV_GROUP_ITEMS = [
    ("水印", ("generate", "extract", "blind", "text")),
    ("码工具", ("codegen", "decode")),
    ("批量与修复", ("batch", "api", "subtitle")),
    ("分析与恢复", ("attack", "recovery", "capacity")),
    ("扩展", ("plugins", "console", "settings", "about")),
]
TAB_GROUPS = {key: group for group, keys in NAV_GROUP_ITEMS for key in keys}

# 仅在会使用/展示“当前图片”的页面显示标题栏当前图片控件。
CURRENT_IMAGE_TABS = {"generate", "extract", "blind", "decode", "attack", "recovery"}
PLUGIN_NAV_GROUP = "插件页签"


def _app_icon_path() -> Optional[Path]:
    """返回运行时应用图标路径：优先高清 app_icon.png，兼容旧资源 logo.png。"""
    for name in ("app_icon.png", "logo.png"):
        path = asset_path(name)
        if path.is_file():
            return path
    return None


def _macos_objc_bridge():
    """加载 macOS Objective-C 运行时调用桥；非 macOS 或失败时返回 None。"""
    if sys.platform != "darwin":
        return None
    try:
        import ctypes
        objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
        objc.objc_getClass.restype = ctypes.c_void_p
        objc.objc_getClass.argtypes = [ctypes.c_char_p]
        objc.sel_registerName.restype = ctypes.c_void_p
        objc.sel_registerName.argtypes = [ctypes.c_char_p]
        msg = objc.objc_msgSend

        def sel(name: str):
            return objc.sel_registerName(name.encode())

        def call(restype, argtypes, obj, selector, *args):
            msg.restype = restype
            msg.argtypes = [ctypes.c_void_p, ctypes.c_void_p, *argtypes]
            return msg(obj, selector, *args)

        def nsstring(value: str):
            return call(ctypes.c_void_p, [ctypes.c_char_p],
                        objc.objc_getClass(b"NSString"), sel("stringWithUTF8String:"),
                        str(value).encode("utf-8"))

        return objc, call, sel, nsstring
    except Exception:  # noqa: BLE001
        return None


def _apply_macos_dock_icon() -> None:
    """macOS 从 python -m 启动时设置 Dock / Cmd-Tab 图标，避免显示默认 Python 图标。"""
    if sys.platform != "darwin":
        return
    try:
        qt_app = QApplication.instance()
        if qt_app is None or qt_app.platformName() != "cocoa":
            return
        icon_path = _app_icon_path()
        if icon_path is None:
            return
        import ctypes
        objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
        objc.objc_getClass.restype = ctypes.c_void_p
        objc.objc_getClass.argtypes = [ctypes.c_char_p]
        objc.sel_registerName.restype = ctypes.c_void_p
        objc.sel_registerName.argtypes = [ctypes.c_char_p]
        msg = objc.objc_msgSend
        sel = lambda name: objc.sel_registerName(name.encode())

        def call(restype, argtypes, obj, selector, *args):
            msg.restype = restype
            msg.argtypes = [ctypes.c_void_p, ctypes.c_void_p, *argtypes]
            return msg(obj, selector, *args)

        nsapp = call(ctypes.c_void_p, [], objc.objc_getClass(b"NSApplication"), sel("sharedApplication"))
        if not nsapp:
            return
        nsstr = call(ctypes.c_void_p, [ctypes.c_char_p], objc.objc_getClass(b"NSString"),
                     sel("stringWithUTF8String:"), str(icon_path).encode("utf-8"))
        if not nsstr:
            return
        allocated = call(ctypes.c_void_p, [], objc.objc_getClass(b"NSImage"), sel("alloc"))
        if not allocated:
            return
        image = call(ctypes.c_void_p, [ctypes.c_void_p], allocated,
                     sel("initWithContentsOfFile:"), nsstr)
        if not image:
            return
        call(None, [ctypes.c_void_p], nsapp, sel("setApplicationIconImage:"), image)
    except Exception:  # noqa: BLE001
        pass


class _NSSize(ctypes.Structure):
    _fields_ = [("width", ctypes.c_double), ("height", ctypes.c_double)]


class _NSRect(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double),
                ("width", ctypes.c_double), ("height", ctypes.c_double)]


def apply_application_icon(app: QApplication) -> None:
    """为窗口、任务栏与 macOS Dock 设置应用图标。"""
    icon_path = _app_icon_path()
    if icon_path is None:
        return
    icon = QIcon(str(icon_path))
    if icon.isNull():
        return
    app.setWindowIcon(icon)
    if sys.platform == "darwin":
        _apply_macos_dock_icon()
        # 等应用完成启动后再应用一次，防止系统在启动阶段重置 Dock 图标。
        QTimer.singleShot(0, _apply_macos_dock_icon)


class TaskThread(QThread):
    """在后台线程运行耗时函数，结果通过 Qt 信号回到主线程。"""

    succeeded = Signal(object)
    failed = Signal(object, str)
    progressed = Signal(float, str)

    def __init__(self, worker: Callable[[], Any], parent: Optional[QObject] = None) -> None:
        super().__init__(parent)
        self.worker = worker

    def run(self) -> None:  # noqa: D401
        try:
            result = self.worker()
        except Exception as exc:  # noqa: BLE001
            self.failed.emit(exc, traceback.format_exc())
            return
        self.succeeded.emit(result)


class WatermarkApp(QMainWindow):
    """PySide6 主应用：侧边栏导航 + 内容堆栈 + 状态栏 + 可折叠日志 + 后台任务。"""

    log_posted = Signal(str)
    toast_posted = Signal(str, str)
    progress_posted = Signal(float, str)
    call_posted = Signal(object)
    refresh_plugins_requested = Signal()

    def __init__(self, parent: Optional[QWidget] = None, theme_name: Optional[str] = None,
                 plugin_dirs: Optional[list[str]] = None, initial_tab: Optional[str] = None,
                 default_plugin_dir: Optional[str] = None,
                 config_path: Optional[str] = None):
        super().__init__(parent)
        self.qt_app = QApplication.instance()
        if self.qt_app is None:
            self.qt_app = QApplication(sys.argv[:1])
        apply_application_icon(self.qt_app)
        if not self.qt_app.windowIcon().isNull():
            self.setWindowIcon(self.qt_app.windowIcon())
        self.config = GuiConfig(config_path)
        set_active_config(self.config)
        self.theme = ThemeManager(self.qt_app, theme_name or self.config.get("theme", "light"))
        self.setWindowTitle("Qcore 工具集")
        win_cfg = self.config.get("window", {})
        if not isinstance(win_cfg, dict):
            win_cfg = {}
        self._min_window_width, self._min_window_height = normalize_window_min_size(
            win_cfg.get("min_width"), win_cfg.get("min_height")
        )
        min_w_limits, min_h_limits = self.window_min_limits()
        self._min_window_width = max(min_w_limits[0], min(min_w_limits[1], self._min_window_width))
        self._min_window_height = max(min_h_limits[0], min(min_h_limits[1], self._min_window_height))
        screen_w, screen_h = self._available_screen_max_size()
        self._max_window_width, self._max_window_height = resolve_window_max_size(
            win_cfg.get("max_width"), win_cfg.get("max_height"),
            self._min_window_width, self._min_window_height, screen_w, screen_h,
        )
        self.setMaximumSize(self._max_window_width, self._max_window_height)
        self.setMinimumSize(self._min_window_width, self._min_window_height)
        self.resize(1360, 860)
        geo = self.config.get("geometry", "")
        if isinstance(geo, str) and geo.strip():
            try:
                from PySide6.QtCore import QByteArray
                self.restoreGeometry(QByteArray.fromHex(geo.encode("ascii")))
            except Exception:  # noqa: BLE001
                pass

        self.current_image_path: Optional[str] = None
        self.busy = False
        self.cancel_event = threading.Event()
        self._thread: Optional[TaskThread] = None
        self._closing = False
        self._log_lines: list[str] = []
        self._log_expanded = False
        self._toast_label: Optional[ToastLabel] = None
        self.tab_instances: dict[str, BaseTab] = {}
        self.tab_widgets: dict[str, BaseTab] = self.tab_instances
        self.tab_titles: dict[str, str] = {}
        self.tab_descriptions: dict[str, str] = {}
        self.nav_buttons: dict[str, QPushButton] = {}
        self.plugin_tab_widgets: list[QWidget] = []
        self.plugin_nav_widgets: list[QWidget] = []
        self.current_key: Optional[str] = None
        self._nav_group_widgets: dict[str, QWidget] = {}
        self._nav_group_headers: dict[str, QPushButton] = {}
        self._nav_group_bodies: dict[str, QWidget] = {}
        self._nav_group_body_layouts: dict[str, QVBoxLayout] = {}
        self._nav_group_arrows: dict[str, QLabel] = {}
        self._drag_drop_enabled = True
        self._refreshing_plugins = False
        layout_cfg = self.config.get("layout", {})
        if not isinstance(layout_cfg, dict):
            layout_cfg = {}
        self._sidebar_width = self._clamp_sidebar_width(layout_cfg.get("sidebar_width"))
        self._sidebar_collapsed = bool(layout_cfg.get("sidebar_collapsed", False))
        collapsed_groups = layout_cfg.get("nav_collapsed_groups", [])
        if not isinstance(collapsed_groups, (list, tuple, set)):
            collapsed_groups = []
        self._nav_collapsed_groups: set[str] = {
            str(item).strip() for item in collapsed_groups if isinstance(item, str) and item.strip()
        }
        hidden_items = layout_cfg.get("hidden_nav_items", [])
        if not isinstance(hidden_items, (list, tuple, set)):
            hidden_items = []
        self._hidden_nav_items: set[str] = {
            str(item).strip() for item in hidden_items if isinstance(item, str) and item.strip()
        }
        self._sidebar_save_timer = QTimer(self)
        self._sidebar_save_timer.setSingleShot(True)
        self._sidebar_save_timer.setInterval(250)
        self._sidebar_save_timer.timeout.connect(self._save_layout_state)
        self._sidebar_peeking = False
        self._sidebar_peek_armed = False
        self._sidebar_peek_idle = 0
        self._sidebar_peek_timer = QTimer(self)
        self._sidebar_peek_timer.setInterval(80)
        self._sidebar_peek_timer.timeout.connect(self._poll_sidebar_peek)

        self.log_posted.connect(self.log)
        self.toast_posted.connect(lambda msg, kind: self.toast(msg, kind))
        self.progress_posted.connect(self._on_progress)
        self.call_posted.connect(self._invoke_posted)
        self.refresh_plugins_requested.connect(self.refresh_plugins_ui)

        self._build_layout()
        self.theme.apply()
        self._update_theme_button()

        self.plugins = PluginManager(self, plugin_dirs, default_plugin_dir)
        self.plugins.load_all()
        self._build_builtin_tabs()
        self.refresh_plugins_ui()

        target = initial_tab or self.config.get("last_tab", "generate")
        if target not in self.tab_instances or not self.is_nav_item_visible(target):
            visible_tabs = [key for key in self.tab_instances if self.is_nav_item_visible(key)]
            if visible_tabs:
                target = "generate" if "generate" in visible_tabs else visible_tabs[0]
            elif "settings" in self.tab_instances:
                target = "settings"
            else:
                target = next(iter(self.tab_instances))
        self._select_tab(target)
        self.setAcceptDrops(True)

        for seq in (QKeySequence("Ctrl+Return"), QKeySequence("Meta+Return")):
            QShortcut(seq, self, activated=self._on_primary_shortcut)
        for seq in (QKeySequence("Ctrl+L"), QKeySequence("Meta+L")):
            QShortcut(seq, self, activated=self._on_focus_path_shortcut)
        for seq in (QKeySequence("Ctrl+B"), QKeySequence("Meta+B")):
            QShortcut(seq, self, activated=self.toggle_sidebar)

        self.emit("app_ready")
        self.log("欢迎使用 Qcore 工具集（PySide6）。左侧选择功能页，耗时操作均在后台线程执行。")
        self._sync_plugin_summary()

    def _available_screen_max_size(self) -> tuple[int, int]:
        """返回窗口所在屏幕（无则主屏）的可用区域宽高，自动排除菜单栏/Dock。"""
        screen = self.screen() or QApplication.primaryScreen()
        if screen is None:
            return 0, 0
        geo = screen.availableGeometry()
        return max(0, geo.width()), max(0, geo.height())

    def window_min_limits(self) -> tuple[tuple[int, int], tuple[int, int]]:
        """设置页最小宽高输入框允许的范围：不超过屏幕可用尺寸（离屏等异常场景使用兜底范围）。"""
        screen_w, screen_h = self._available_screen_max_size()
        if screen_w >= DEFAULT_MIN_WINDOW_WIDTH and screen_h >= DEFAULT_MIN_WINDOW_HEIGHT:
            return (
                (MIN_WINDOW_WIDTH_RANGE[0], min(MIN_WINDOW_WIDTH_RANGE[1], screen_w)),
                (MIN_WINDOW_HEIGHT_RANGE[0], min(MIN_WINDOW_HEIGHT_RANGE[1], screen_h)),
            )
        return MIN_WINDOW_WIDTH_RANGE, MIN_WINDOW_HEIGHT_RANGE

    def window_max_limits(self, min_width: int, min_height: int) -> tuple[int, int]:
        """设置页最大宽高输入框允许的上限：屏幕可用尺寸（离屏等异常场景使用兜底上限）。"""
        from .config import MAX_WINDOW_HEIGHT_CAP, MAX_WINDOW_WIDTH_CAP
        screen_w, screen_h = self._available_screen_max_size()
        if screen_w >= min_width and screen_h >= min_height:
            return screen_w, screen_h
        return MAX_WINDOW_WIDTH_CAP, MAX_WINDOW_HEIGHT_CAP

    def _configured_max_window_size(self, min_width: int, min_height: int) -> tuple[int, int]:
        win_cfg = self.config.get("window", {})
        if not isinstance(win_cfg, dict):
            win_cfg = {}
        screen_w, screen_h = self._available_screen_max_size()
        return resolve_window_max_size(
            win_cfg.get("max_width"), win_cfg.get("max_height"),
            min_width, min_height, screen_w, screen_h,
        )

    def apply_window_min_size(self, width: int, height: int, save: bool = True) -> None:
        """应用并持久化窗口最小宽高，供设置页即时调整。"""
        w, h = normalize_window_min_size(width, height)
        min_w_limits, min_h_limits = self.window_min_limits()
        w = max(min_w_limits[0], min(min_w_limits[1], w))
        h = max(min_h_limits[0], min(min_h_limits[1], h))
        mw, mh = self._configured_max_window_size(w, h)
        self._min_window_width, self._min_window_height = w, h
        self._max_window_width, self._max_window_height = mw, mh
        self.setMaximumSize(mw, mh)
        self.setMinimumSize(w, h)
        if save:
            self.config.update_section("window", min_width=w, min_height=h)
            self.config.save()

    def apply_window_max_size(self, width: int, height: int, save: bool = True) -> None:
        """应用并持久化窗口最大宽高；超过屏幕可用尺寸时按屏幕上限夹取。"""
        screen_w, screen_h = self._available_screen_max_size()
        mw, mh = resolve_window_max_size(
            width, height, self._min_window_width, self._min_window_height, screen_w, screen_h,
        )
        self._max_window_width, self._max_window_height = mw, mh
        self.setMaximumSize(mw, mh)
        if save:
            self.config.update_section("window", max_width=mw, max_height=mh)
            self.config.save()

    # ------------------------------------------------------------------ 界面骨架
    def _build_layout(self) -> None:
        central = QWidget()
        self.setCentralWidget(central)
        root = QHBoxLayout(central)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        # 侧边栏与主区域放入可拖动分隔条，宽度可调节且支持收起。
        self.splitter = QSplitter(Qt.Orientation.Horizontal)
        self.splitter.setObjectName("appSplitter")
        self.splitter.setHandleWidth(6)
        self.splitter.setChildrenCollapsible(False)
        root.addWidget(self.splitter)

        # 左侧导航
        self.sidebar = QFrame()
        self.sidebar.setObjectName("sidebar")
        self.sidebar.setMinimumWidth(SIDEBAR_MIN_WIDTH)
        self.sidebar.setMaximumWidth(SIDEBAR_MAX_WIDTH)
        side = QVBoxLayout(self.sidebar)
        side.setContentsMargins(14, 16, 14, 12)
        side.setSpacing(4)
        brand_row = QHBoxLayout()
        brand_row.setSpacing(10)
        logo = QLabel()
        logo.setFixedSize(40, 40)
        logo.setAlignment(Qt.AlignmentFlag.AlignCenter)
        logo.setPixmap(asset_pixmap("logo.png", 40, 40))
        brand_row.addWidget(logo)
        brand_text = QVBoxLayout()
        brand_text.setSpacing(1)
        title_row = QHBoxLayout()
        title_row.setContentsMargins(0, 0, 0, 0)
        title_row.setSpacing(4)
        title = QLabel("Qcore 工具集")
        title.setObjectName("sidebarTitle")
        title_row.addWidget(title)
        title_row.addStretch(1)
        sub = QLabel("水印 · 条码 · 批量处理")
        sub.setObjectName("sidebarSub")
        brand_text.addLayout(title_row)
        brand_text.addWidget(sub)
        brand_row.addLayout(brand_text, 1)
        side.addLayout(brand_row)
        side.addSpacing(8)

        self.nav_scroll = QScrollArea()
        self.nav_scroll.setWidgetResizable(True)
        self.nav_scroll.setFrameShape(QFrame.Shape.NoFrame)
        self.nav_scroll.setObjectName("navScroll")
        self.nav_container = QWidget()
        self.nav_container.setObjectName("navContainer")
        self.nav_layout = QVBoxLayout(self.nav_container)
        self.nav_layout.setContentsMargins(0, 0, 0, 0)
        self.nav_layout.setSpacing(3)
        self.nav_layout.addStretch(1)
        self.nav_scroll.setWidget(self.nav_container)
        side.addWidget(self.nav_scroll, 1)

        footer_card = QFrame()
        footer_card.setObjectName("sidebarFooter")
        footer_layout = QVBoxLayout(footer_card)
        footer_layout.setContentsMargins(8, 8, 8, 8)
        footer_layout.setSpacing(4)
        self.theme_btn = QPushButton("切换到深色主题")
        self.theme_btn.setObjectName("sidebarLink")
        self.theme_btn.setIconSize(QSize(16, 16))
        self.theme_btn.clicked.connect(self.toggle_theme)
        footer_layout.addWidget(self.theme_btn)
        from .. import __version__
        ver = QLabel(f"v{__version__}  ·  跨平台工具集")
        ver.setObjectName("sidebarMuted")
        footer_layout.addWidget(ver)
        self.plugin_summary_label = QLabel("插件：0 个 · 工具 0 个")
        self.plugin_summary_label.setObjectName("sidebarMuted")
        footer_layout.addWidget(self.plugin_summary_label)
        side.addWidget(footer_card)
        self.splitter.addWidget(self.sidebar)

        # 右侧主区域
        self.main = QWidget()
        main_layout = QVBoxLayout(self.main)
        main_layout.setContentsMargins(0, 0, 0, 0)
        main_layout.setSpacing(0)
        self.splitter.addWidget(self.main)
        self.splitter.setStretchFactor(0, 0)
        self.splitter.setStretchFactor(1, 1)
        self.splitter.setCollapsible(0, False)
        self.splitter.setCollapsible(1, False)
        self.splitter.splitterMoved.connect(self._on_splitter_moved)

        header = QFrame()
        self.header = header
        header.setObjectName("appHeader")
        header_layout = QHBoxLayout(header)
        header_layout.setContentsMargins(24, 12, 24, 10)
        header_layout.setSpacing(14)
        self.sidebar_toggle_btn = QPushButton()
        self.sidebar_toggle_btn.setObjectName("sidebarToggle")
        self.sidebar_toggle_btn.setFixedSize(34, 34)
        self.sidebar_toggle_btn.setIconSize(QSize(18, 18))
        self.sidebar_toggle_btn.clicked.connect(self.toggle_sidebar)
        header_layout.addWidget(self.sidebar_toggle_btn, 0, Qt.AlignmentFlag.AlignVCenter)
        left = QVBoxLayout()
        left.setSpacing(4)
        title_row = QHBoxLayout()
        title_row.setSpacing(10)
        self.header_group = QLabel("核心工具")
        self.header_group.setObjectName("groupBadge")
        self.header_title = QLabel("")
        self.header_title.setObjectName("title")
        title_row.addWidget(self.header_group, 0, Qt.AlignmentFlag.AlignVCenter)
        title_row.addWidget(self.header_title, 0, Qt.AlignmentFlag.AlignVCenter)
        title_row.addStretch(1)
        self.header_desc = QLabel("")
        self.header_desc.setObjectName("subtitle")
        self.header_desc.setWordWrap(True)
        left.addLayout(title_row)
        left.addWidget(self.header_desc)
        header_layout.addLayout(left, 1)
        right = QHBoxLayout()
        right.setSpacing(10)
        self.current_chip = CurrentImageChip(self)
        self.current_image_label = self.current_chip.label
        right.addWidget(self.current_chip)
        self.task_badge = QLabel("● 就绪")
        self.task_badge.setObjectName("statusBadge")
        self.task_badge.setProperty("state", "success")
        right.addWidget(self.task_badge)
        self.settings_btn = QPushButton("设置")
        self.settings_btn.setIcon(self._nav_icon("settings"))
        self.settings_btn.setIconSize(QSize(16, 16))
        self.settings_btn.setToolTip("打开设置")
        self.settings_btn.clicked.connect(lambda: self._select_tab("settings"))
        right.addWidget(self.settings_btn)
        header_layout.addLayout(right)
        main_layout.addWidget(header)

        self.stack = QStackedWidget()
        main_layout.addWidget(self.stack, 1)

        # 底部状态栏与可折叠日志
        self.log_panel = QFrame()
        self.log_panel.setObjectName("card")
        log_layout = QVBoxLayout(self.log_panel)
        log_layout.setContentsMargins(12, 8, 12, 8)
        self.log_text = QPlainTextEdit()
        self.log_text.setObjectName("log")
        self.log_text.setReadOnly(True)
        self.log_text.setMinimumHeight(110)
        self.log_text.setMaximumHeight(150)
        log_layout.addWidget(self.log_text)
        self.log_panel.setVisible(False)
        main_layout.addWidget(self.log_panel)

        status_bar = QWidget()
        status_bar.setObjectName("appStatusBar")
        status_layout = QHBoxLayout(status_bar)
        status_layout.setContentsMargins(22, 6, 22, 8)
        status_layout.setSpacing(8)
        self.status_label = QLabel("就绪")
        self.status_label.setObjectName("muted")
        status_layout.addWidget(self.status_label, 1)
        self.progress = QProgressBar()
        self.progress.setFixedWidth(220)
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        status_layout.addWidget(self.progress)
        self.cancel_btn = QPushButton("取消任务")
        set_active(self.cancel_btn, False)
        self.cancel_btn.clicked.connect(self.cancel_current)
        status_layout.addWidget(self.cancel_btn)
        self.log_toggle_btn = QPushButton("▸ 运行日志")
        self.log_toggle_btn.clicked.connect(self._toggle_log)
        status_layout.addWidget(self.log_toggle_btn)
        self.log_copy_btn = QPushButton("复制日志")
        self.log_copy_btn.clicked.connect(self._copy_log)
        status_layout.addWidget(self.log_copy_btn)
        self.log_clear_btn = QPushButton("清空日志")
        self.log_clear_btn.clicked.connect(self._clear_log)
        status_layout.addWidget(self.log_clear_btn)
        main_layout.addWidget(status_bar)

        self._toast_label = ToastLabel(self)
        self._toast_label.hide()
        self._apply_sidebar_state()

    # ------------------------------------------------------------------ 侧边栏布局
    @staticmethod
    def _clamp_sidebar_width(value: Any) -> int:
        try:
            width = int(value)
        except (TypeError, ValueError):
            width = SIDEBAR_DEFAULT_WIDTH
        if width <= 0:
            width = SIDEBAR_DEFAULT_WIDTH
        return max(SIDEBAR_MIN_WIDTH, min(SIDEBAR_MAX_WIDTH, width))

    def _set_splitter_handle_visible(self, visible: bool) -> None:
        handle = self.splitter.handle(1)
        if handle is not None:
            handle.setVisible(visible)

    def _apply_sidebar_state(self, save: bool = False) -> None:
        """按当前折叠/悬停预览状态显示或隐藏侧边栏并恢复宽度。"""
        show_sidebar = (not self._sidebar_collapsed) or self._sidebar_peeking
        self.splitter.setHandleWidth(0 if self._sidebar_collapsed else 6)
        if not show_sidebar:
            self.sidebar.hide()
            self._set_splitter_handle_visible(False)
        else:
            self.sidebar.show()
            self._set_splitter_handle_visible(not self._sidebar_collapsed)
            total = self.splitter.width()
            if total <= 0:
                total = 1360
            width = self._clamp_sidebar_width(self._sidebar_width)
            if total > SIDEBAR_MAIN_MIN_WIDTH + SIDEBAR_MIN_WIDTH:
                width = min(width, total - SIDEBAR_MAIN_MIN_WIDTH)
            self.splitter.setSizes([width, max(1, total - width)])
        self._update_sidebar_toggle()
        self._update_native_titlebar_layout()
        if save:
            self._save_layout_state()

    def _on_splitter_moved(self, pos: int, index: int) -> None:
        if self._sidebar_collapsed:
            return
        sizes = self.splitter.sizes()
        if not sizes:
            return
        width = self._clamp_sidebar_width(sizes[0])
        if width != self._sidebar_width:
            self._sidebar_width = width
            self._update_native_titlebar_layout()
            self._sidebar_save_timer.start()

    def _nav_group_collapsed_list(self) -> list[str]:
        ordered = [group for group, _keys in NAV_GROUP_ITEMS] + [PLUGIN_NAV_GROUP]
        result = [group for group in ordered if group in self._nav_collapsed_groups]
        result.extend(sorted(self._nav_collapsed_groups.difference(ordered)))
        return result

    def _save_nav_groups_state(self) -> None:
        self.config.update_section(
            "layout",
            nav_collapsed_groups=self._nav_group_collapsed_list(),
        )
        self.config.save()

    def _save_layout_state(self) -> None:
        self.config.update_section(
            "layout",
            sidebar_width=self._sidebar_width,
            sidebar_collapsed=self._sidebar_collapsed,
            nav_collapsed_groups=self._nav_group_collapsed_list(),
        )
        self.config.save()

    def set_sidebar_collapsed(self, collapsed: bool, save: bool = True) -> None:
        collapsed = bool(collapsed)
        if collapsed == self._sidebar_collapsed:
            return
        if collapsed:
            sizes = self.splitter.sizes()
            if len(sizes) >= 2 and sizes[0] >= SIDEBAR_MIN_WIDTH:
                self._sidebar_width = self._clamp_sidebar_width(sizes[0])
        self._sidebar_collapsed = collapsed
        self._sidebar_peeking = False
        self._sidebar_peek_idle = 0
        self._sidebar_peek_armed = False
        self._apply_sidebar_state(save=save)
        if collapsed:
            self._sidebar_peek_timer.start()
        else:
            self._sidebar_peek_timer.stop()

    def toggle_sidebar(self) -> None:
        self.set_sidebar_collapsed(not self._sidebar_collapsed)

    def _native_sidebar_button_rect(self):
        """返回 macOS 原生标题栏按钮的 Qt 全局矩形（无则 None）。"""
        button = getattr(self, "_native_sidebar_button", None)
        window = getattr(self, "_native_sidebar_window", None)
        if not button or not window:
            return None
        bridge = _macos_objc_bridge()
        screen = QApplication.primaryScreen()
        if bridge is None or screen is None:
            return None
        import ctypes
        objc, call, sel, nsstring = bridge
        try:
            class _NSRect(ctypes.Structure):
                _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double),
                            ("width", ctypes.c_double), ("height", ctypes.c_double)]
            bounds = call(_NSRect, [], button, sel("bounds"))
            win_rect = call(_NSRect, [_NSRect, ctypes.c_void_p], button,
                            sel("convertRect:toView:"), bounds, None)
            screen_rect = call(_NSRect, [_NSRect], window, sel("convertRectToScreen:"), win_rect)
            height = screen.geometry().height()
            return QRect(
                int(round(screen_rect.x)),
                int(round(height - (screen_rect.y + screen_rect.height))),
                max(1, int(round(screen_rect.width))),
                max(1, int(round(screen_rect.height))),
            )
        except Exception:  # noqa: BLE001
            return None

    def _sidebar_toggle_global_rect(self):
        button = getattr(self, "sidebar_toggle_btn", None)
        if button is not None and button.isVisible():
            return QRect(button.mapToGlobal(QPoint(0, 0)), button.size())
        return self._native_sidebar_button_rect()

    def _show_sidebar_peek(self) -> None:
        if not self._sidebar_collapsed or self._sidebar_peeking:
            return
        self._sidebar_peeking = True
        self._sidebar_peek_idle = 0
        self._apply_sidebar_state()

    def _hide_sidebar_peek(self) -> None:
        if not self._sidebar_peeking:
            return
        self._sidebar_peeking = False
        self._sidebar_peek_idle = 0
        self._apply_sidebar_state()

    def _update_sidebar_peek(self, pos: Optional[QPoint] = None) -> None:
        """收起状态下检测光标位置：悬停切换按钮时临时显示侧边栏，移出按钮与侧边栏后隐藏。"""
        if not self._sidebar_collapsed:
            return
        if pos is None:
            pos = QCursor.pos()
        button_rect = self._sidebar_toggle_global_rect()
        if button_rect is not None:
            button_rect = button_rect.adjusted(-2, -2, 2, 2)
        on_button = bool(button_rect is not None and button_rect.contains(pos))
        if not self._sidebar_peek_armed:
            # 点击收起后光标仍在按钮上，先离开按钮再允许悬停预览。
            if not on_button:
                self._sidebar_peek_armed = True
            return
        if on_button:
            self._sidebar_peek_idle = 0
            self._show_sidebar_peek()
            return
        if self._sidebar_peeking:
            sidebar_rect = QRect(self.sidebar.mapToGlobal(QPoint(0, 0)), self.sidebar.size())
            if sidebar_rect.contains(pos):
                self._sidebar_peek_idle = 0
            else:
                self._sidebar_peek_idle += 1
                if self._sidebar_peek_idle >= 2:
                    self._hide_sidebar_peek()

    def _poll_sidebar_peek(self) -> None:
        if not self._sidebar_collapsed:
            self._sidebar_peek_timer.stop()
            return
        if not self.isVisible():
            self._hide_sidebar_peek()
            return
        if not self.isActiveWindow():
            self._hide_sidebar_peek()
            return
        self._update_sidebar_peek()

    def _update_sidebar_toggle(self) -> None:
        if hasattr(self, "sidebar_toggle_btn"):
            icon_name = "icon_sidebar.png" if self._sidebar_collapsed else "icon_sidebar_expanded.png"
            self.sidebar_toggle_btn.setIcon(self._themed_icon(icon_name, "nav_icon"))
            if self._sidebar_collapsed:
                self.sidebar_toggle_btn.setToolTip("展开侧边栏（Ctrl+B）")
                self.sidebar_toggle_btn.setAccessibleName("展开侧边栏")
            else:
                self.sidebar_toggle_btn.setToolTip("收起侧边栏（Ctrl+B）")
                self.sidebar_toggle_btn.setAccessibleName("收起侧边栏")
        if getattr(self, "_native_sidebar_button", None):
            self._update_native_sidebar_button()

    def reset_sidebar_layout(self, save: bool = True) -> None:
        """恢复侧边栏默认宽度与展开状态。"""
        self._sidebar_save_timer.stop()
        self._sidebar_peek_timer.stop()
        self._sidebar_peeking = False
        self._sidebar_peek_armed = False
        self._sidebar_peek_idle = 0
        self._sidebar_width = SIDEBAR_DEFAULT_WIDTH
        self._sidebar_collapsed = False
        self._nav_collapsed_groups.clear()
        self._hidden_nav_items.clear()
        for title in list(self._nav_group_widgets):
            self._apply_nav_group_state(title)
        self._apply_nav_visibility()
        self._refresh_settings_nav_items()
        self._apply_sidebar_state(save=save)

    # ------------------------------------------------------------------ 导航分类折叠
    def _apply_nav_group_state(self, title: str) -> None:
        collapsed = title in self._nav_collapsed_groups
        arrow = self._nav_group_arrows.get(title)
        if arrow is not None:
            arrow.setText("▸" if collapsed else "▾")
        body = self._nav_group_bodies.get(title)
        if body is not None:
            body.setVisible(not collapsed)
        header = self._nav_group_headers.get(title)
        if header is not None:
            action = "展开" if collapsed else "折叠"
            header.setToolTip(f"{action} {title}")
            header.setAccessibleName(f"{action} {title}")

    def _set_nav_group_collapsed(self, title: str, collapsed: bool, save: bool = True) -> None:
        if title not in self._nav_group_widgets:
            return
        collapsed = bool(collapsed)
        if collapsed:
            changed = title not in self._nav_collapsed_groups
            self._nav_collapsed_groups.add(title)
        else:
            changed = title in self._nav_collapsed_groups
            self._nav_collapsed_groups.discard(title)
        self._apply_nav_group_state(title)
        if changed and save:
            self._save_nav_groups_state()

    def set_nav_group_collapsed(self, title: str, collapsed: bool, save: bool = True) -> None:
        self._set_nav_group_collapsed(title, collapsed, save=save)

    def toggle_nav_group(self, title: str, save: bool = True) -> None:
        self._set_nav_group_collapsed(title, title not in self._nav_collapsed_groups, save=save)

    def is_nav_group_collapsed(self, title: str) -> bool:
        return title in self._nav_collapsed_groups

    # ------------------------------------------------------------------ 导航条目显隐
    def is_nav_item_visible(self, key: str) -> bool:
        return key not in self._hidden_nav_items

    def _apply_nav_visibility(self) -> None:
        for key, button in self.nav_buttons.items():
            button.setVisible(key not in self._hidden_nav_items)
        for title, holder in self._nav_group_widgets.items():
            visible = any(
                key not in self._hidden_nav_items and self._nav_group_for_tab(key) == title
                for key in self.nav_buttons
            )
            holder.setVisible(visible)
            if visible:
                self._apply_nav_group_state(title)

    def set_nav_item_visible(self, key: str, visible: bool, save: bool = True) -> None:
        if key not in self.tab_instances and key not in self.nav_buttons:
            return
        visible = bool(visible)
        changed = (key in self._hidden_nav_items) if visible else (key not in self._hidden_nav_items)
        if visible:
            self._hidden_nav_items.discard(key)
        else:
            self._hidden_nav_items.add(key)
        if not changed:
            return
        self._apply_nav_visibility()
        if save:
            self.config.update_section("layout", hidden_nav_items=sorted(self._hidden_nav_items))
            self.config.save()

    def _refresh_settings_nav_items(self) -> None:
        settings_tab = self.tab_instances.get("settings")
        refresh = getattr(settings_tab, "refresh_nav_visibility_items", None)
        if callable(refresh):
            try:
                refresh()
            except Exception as exc:  # noqa: BLE001
                self.log(f"刷新导航栏条目设置失败：{exc}")

    def _nav_group_for_tab(self, key: str) -> Optional[str]:
        group = TAB_GROUPS.get(key)
        if group is None and key.startswith("plugin:"):
            return PLUGIN_NAV_GROUP
        return group

    def _add_nav_group(self, title: str) -> QWidget:
        holder = QWidget()
        holder.setObjectName("navGroup")
        layout = QVBoxLayout(holder)
        layout.setContentsMargins(0, 6, 0, 0)
        layout.setSpacing(2)
        header = QPushButton()
        header.setObjectName("sidebarGroupButton")
        header.setCursor(Qt.CursorShape.PointingHandCursor)
        header.setMinimumHeight(28)
        header_row = QHBoxLayout(header)
        header_row.setContentsMargins(8, 4, 8, 2)
        header_row.setSpacing(4)
        title_label = QLabel(title)
        title_label.setObjectName("sidebarGroupText")
        title_label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        arrow = QLabel("▾")
        arrow.setObjectName("sidebarGroupArrow")
        arrow.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        header_row.addWidget(title_label)
        header_row.addStretch(1)
        header_row.addWidget(arrow)
        header.clicked.connect(lambda _checked=False, t=title: self.toggle_nav_group(t))
        layout.addWidget(header)
        body = QWidget()
        body.setObjectName("navGroupBody")
        body_layout = QVBoxLayout(body)
        body_layout.setContentsMargins(0, 0, 0, 0)
        body_layout.setSpacing(2)
        layout.addWidget(body)
        self._nav_group_widgets[title] = holder
        self._nav_group_headers[title] = header
        self._nav_group_bodies[title] = body
        self._nav_group_body_layouts[title] = body_layout
        self._nav_group_arrows[title] = arrow
        self._apply_nav_group_state(title)
        # 插入到 stretch 之前
        self.nav_layout.insertWidget(max(0, self.nav_layout.count() - 1), holder)
        return holder

    def _add_nav_button(self, key: str, title: str, tooltip: str = "",
                        group: Optional[str] = None, parent_layout: Optional[QVBoxLayout] = None) -> QPushButton:
        button = QPushButton(title)
        button.setObjectName("sidebarButton")
        button.setCheckable(True)
        button.setIcon(self._nav_icon(key))
        button.setIconSize(QSize(20, 20))
        button.setMinimumHeight(40)
        button.setToolTip(tooltip)
        button.clicked.connect(lambda _checked=False, k=key: self._select_tab(k))
        if parent_layout is not None:
            parent_layout.addWidget(button)
        else:
            group_title = group or TAB_GROUPS.get(key, "工具")
            holder = self._nav_group_widgets.get(group_title)
            if holder is None:
                holder = self._add_nav_group(group_title)
            body_layout = self._nav_group_body_layouts.get(group_title)
            if body_layout is None:
                body_layout = holder.layout()
            body_layout.addWidget(button)
        self.nav_buttons[key] = button
        return button

    def _build_builtin_tabs(self) -> None:
        from .tab_about import AboutTab, SettingsTab
        from .tab_api import ApiBatchTab
        from .tab_attack import AttackTab
        from .tab_batch import BatchTab
        from .tab_blind import BlindTab
        from .tab_capacity import CapacityTab
        from .tab_codegen import CodeGenTab
        from .tab_console import ConsoleTab
        from .tab_decode import DecodeTab
        from .tab_extract import ExtractTab
        from .tab_generate import GenerateTab
        from .tab_plugins import PluginsTab
        from .tab_recovery import RecoveryTab
        from .tab_subtitle import SubtitleTab
        from .tab_text import TextTab

        classes = {
            "generate": GenerateTab, "codegen": CodeGenTab, "decode": DecodeTab, "extract": ExtractTab, "blind": BlindTab,
            "text": TextTab, "subtitle": SubtitleTab,
            "batch": BatchTab, "api": ApiBatchTab, "attack": AttackTab,
            "recovery": RecoveryTab, "capacity": CapacityTab, "plugins": PluginsTab,
            "console": ConsoleTab, "settings": SettingsTab, "about": AboutTab,
        }
        shortcuts: dict[str, str] = {}
        for index, (key, title, desc) in enumerate(BUILTIN_TABS):
            cls = classes[key]
            tab = cls(None, self)
            self.stack.addWidget(tab)
            self.tab_instances[key] = tab
            self.tab_titles[key] = title
            self.tab_descriptions[key] = desc
            if index < 9:
                shortcut = f"Ctrl+{index + 1}"
                shortcuts[key] = shortcut
                QShortcut(QKeySequence(shortcut), self, activated=lambda k=key: self._select_tab(k))
        for group_title, keys in NAV_GROUP_ITEMS:
            present = [key for key in keys if key in self.tab_instances]
            if not present:
                continue
            self._add_nav_group(group_title)
            for key in present:
                desc = self.tab_descriptions[key]
                shortcut = shortcuts.get(key, "")
                tooltip = f"{desc}\n快捷键：{shortcut}" if shortcut else desc
                self._add_nav_button(key, self.tab_titles[key], tooltip, group=group_title)
        self._apply_nav_visibility()
        self._refresh_settings_nav_items()

    def _select_tab(self, key: str) -> None:
        if key not in self.tab_instances:
            return
        self.current_key = key
        widget = self.tab_instances[key]
        self.stack.setCurrentWidget(widget)
        for k, button in self.nav_buttons.items():
            button.blockSignals(True)
            button.setChecked(k == key)
            button.blockSignals(False)
        self.header_title.setText(self.tab_titles.get(key, ""))
        self.header_desc.setText(self.tab_descriptions.get(key, ""))
        group = self._nav_group_for_tab(key)
        if group is None:
            group = "工具"
        if group in self._nav_collapsed_groups:
            self._set_nav_group_collapsed(group, False)
        self.header_group.setText(group)
        self._sync_current_image_visibility()
        self._update_native_titlebar()
        self.config.set("last_tab", key)
        if self.current_image_path and hasattr(widget, "on_current_image_changed"):
            try:
                widget.on_current_image_changed(self.current_image_path)
            except Exception:  # noqa: BLE001
                pass

    def _tab_uses_current_image(self, key: Optional[str]) -> bool:
        return key in CURRENT_IMAGE_TABS

    def _sync_current_image_visibility(self) -> None:
        show_chip = self._tab_uses_current_image(self.current_key)
        if hasattr(self, "current_chip"):
            self.current_chip.setVisible(show_chip)

    def refresh_plugins_ui(self) -> None:
        if self._refreshing_plugins:
            return
        self._refreshing_plugins = True
        try:
            # 移除旧插件页签与导航
            for widget in list(self.plugin_tab_widgets):
                try:
                    self.stack.removeWidget(widget)
                    widget.deleteLater()
                except Exception:  # noqa: BLE001
                    pass
            self.plugin_tab_widgets.clear()
            for widget in list(self.plugin_nav_widgets):
                try:
                    widget.setParent(None)
                    widget.deleteLater()
                except Exception:  # noqa: BLE001
                    pass
            self.plugin_nav_widgets.clear()
            for key in [k for k in list(self.tab_instances) if k.startswith("plugin:")]:
                self.tab_instances.pop(key, None)
                self.tab_titles.pop(key, None)
                self.tab_descriptions.pop(key, None)
                btn = self.nav_buttons.pop(key, None)
                if btn is not None:
                    try:
                        btn.setParent(None)
                        btn.deleteLater()
                    except Exception:  # noqa: BLE001
                        pass
            # 添加插件页签
            for info in self.plugins.tabs:
                key = f"plugin:{info.plugin_name}:{info.title}"
                container = QWidget()
                try:
                    child = info.factory(container, self.plugins.api_for(info.plugin_name))
                    if child is not None and child is not container:
                        layout = container.layout()
                        if layout is None:
                            layout = QVBoxLayout(container)
                            layout.setContentsMargins(0, 0, 0, 0)
                        child.setParent(container)
                        layout.addWidget(child)
                except Exception as exc:  # noqa: BLE001
                    layout = container.layout()
                    if layout is None:
                        layout = QVBoxLayout(container)
                        layout.setContentsMargins(0, 0, 0, 0)
                    label = QLabel(f"插件页签构建失败：{exc}")
                    label.setWordWrap(True)
                    layout.addWidget(label)
                    self.log(f"插件页签构建失败 {info.title}：{exc}")
                self.stack.addWidget(container)
                self.tab_instances[key] = container  # type: ignore[assignment]
                self.tab_widgets[key] = container  # type: ignore[assignment]
                self.tab_titles[key] = info.title
                self.tab_descriptions[key] = info.description
                self.plugin_tab_widgets.append(container)
                holder = self._nav_group_widgets.get(PLUGIN_NAV_GROUP)
                if holder is None:
                    holder = self._add_nav_group(PLUGIN_NAV_GROUP)
                body_layout = self._nav_group_body_layouts.get(PLUGIN_NAV_GROUP)
                if body_layout is None:
                    body_layout = holder.layout()
                nav = self._add_nav_button(key, info.title, info.description,
                                           parent_layout=body_layout)
                self.plugin_nav_widgets.append(nav)
            self._sync_plugin_summary()
            plugins_tab = self.tab_instances.get("plugins")
            if plugins_tab is not None and hasattr(plugins_tab, "refresh_view"):
                plugins_tab.refresh_view()
            self._apply_nav_visibility()
            self._refresh_settings_nav_items()
        finally:
            self._refreshing_plugins = False

    def _sync_plugin_summary(self) -> None:
        try:
            ok = sum(1 for r in self.plugins.records if r.error is None)
            text = f"插件：{len(self.plugins.records)} 个（成功 {ok}） · 工具 {len(self.plugins.tools)} 个"
            self.plugin_summary_label.setText(text)
        except Exception:  # noqa: BLE001
            pass

    # ------------------------------------------------------------------ 状态与消息
    def toast(self, message: str, kind: str = "info", action_text: str = "",
              action: Optional[Callable[[], Any]] = None) -> None:
        if self._toast_label is not None:
            self._toast_label.show_message(message, kind, action_text=action_text, action=action)
            self._position_toast()

    def post_toast(self, message: str, kind: str = "info") -> None:
        self.toast_posted.emit(message, kind)

    def _position_toast(self) -> None:
        if self._toast_label is None or not self._toast_label.isVisible():
            return
        hint = self._toast_label.sizeHint()
        width = min(max(hint.width(), 220), max(260, self.width() - 120))
        height = max(hint.height(), 34)
        self._toast_label.setGeometry((self.width() - width) // 2, 74, width, height)

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        if self._sidebar_collapsed and not self._sidebar_peek_timer.isActive():
            self._sidebar_peek_timer.start()
        QTimer.singleShot(0, self._apply_native_titlebar_theme)
        QTimer.singleShot(0, self._install_native_sidebar_button)
        QTimer.singleShot(0, _apply_macos_dock_icon)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        self._position_toast()
        self._update_native_titlebar_layout()

    def log(self, message: str) -> None:
        line = f"[{datetime.now().strftime('%H:%M:%S')}] {message}"
        self._log_lines.append(line)
        if len(self._log_lines) > 1000:
            self._log_lines = self._log_lines[-1000:]
        try:
            self.log_text.appendPlainText(line)
            bar = self.log_text.verticalScrollBar()
            bar.setValue(bar.maximum())
        except Exception:  # noqa: BLE001
            pass

    def post_log(self, message: str) -> None:
        self.log_posted.emit(str(message))

    def post(self, callback: Callable[[], Any]) -> None:
        self.call_posted.emit(callback)

    def _invoke_posted(self, callback: Any) -> None:
        try:
            if callable(callback):
                callback()
        except Exception:  # noqa: BLE001
            self.log(f"回调执行异常：{traceback.format_exc()}")

    def post_progress(self, fraction: float, text: str = "") -> None:
        self.progress_posted.emit(float(fraction), str(text))

    def _on_progress(self, fraction: float, text: str) -> None:
        try:
            self.progress.setValue(int(max(0.0, min(1.0, fraction)) * 100))
        except Exception:  # noqa: BLE001
            pass
        if text:
            self.status_label.setText(text)

    def _toggle_log(self) -> None:
        self._log_expanded = not self._log_expanded
        self.log_panel.setVisible(self._log_expanded)
        self.log_toggle_btn.setText("▾ 运行日志" if self._log_expanded else "▸ 运行日志")

    def _copy_log(self) -> None:
        if not self._log_lines:
            self.toast("暂无日志可复制", "warning")
            return
        copy_to_clipboard(self, "\n".join(self._log_lines))
        self.toast("已复制运行日志", "success")

    def _clear_log(self) -> None:
        self._log_lines.clear()
        self.log_text.clear()
        self.toast("已清空运行日志")

    def toggle_theme(self) -> None:
        name = self.theme.toggle()
        self.config.set("theme", name, autosave=True)
        self._update_theme_button()
        for tab in self.tab_instances.values():
            handler = getattr(tab, "on_theme_changed", None)
            if callable(handler):
                try:
                    handler()
                except Exception:  # noqa: BLE001
                    pass
        self.log(f"已切换到{'深色' if name == 'dark' else '浅色'}主题")

    def _themed_icon(self, name: str, color_key: str):
        pal = self.theme.palette
        return tinted_icon(name, pal.get(color_key, ""))

    def _apply_native_titlebar_theme(self) -> None:
        """macOS：让原生标题栏与内容头部使用同一主题底色，并随主题切换同步。"""
        if sys.platform != "darwin":
            return
        try:
            qt_app = QApplication.instance()
            if qt_app is None or qt_app.platformName() != "cocoa":
                return
            import ctypes
            objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
            objc.objc_getClass.restype = ctypes.c_void_p
            objc.objc_getClass.argtypes = [ctypes.c_char_p]
            objc.sel_registerName.restype = ctypes.c_void_p
            objc.sel_registerName.argtypes = [ctypes.c_char_p]
            msg = objc.objc_msgSend
            sel = lambda name: objc.sel_registerName(name.encode())

            def call(restype, argtypes, obj, selector, *args):
                msg.restype = restype
                msg.argtypes = [ctypes.c_void_p, ctypes.c_void_p, *argtypes]
                return msg(obj, selector, *args)

            nsapp = call(ctypes.c_void_p, [], objc.objc_getClass(b"NSApplication"), sel("sharedApplication"))
            windows = call(ctypes.c_void_p, [], nsapp, sel("windows"))
            count = int(call(ctypes.c_ulong, [], windows, sel("count")))
            target = None
            for index in range(count):
                window = call(ctypes.c_void_p, [ctypes.c_ulong], windows, sel("objectAtIndex:"), index)
                title_obj = call(ctypes.c_void_p, [], window, sel("title"))
                if not title_obj:
                    continue
                utf8_ptr = call(ctypes.c_void_p, [], title_obj, sel("UTF8String"))
                if not utf8_ptr:
                    continue
                if ctypes.c_char_p(utf8_ptr).value.decode("utf-8", "ignore") == self.windowTitle():
                    target = window
                    break
            if not target:
                return
            header = QColor(self.theme.palette.get("header", "#FFFFFF"))
            color = call(ctypes.c_void_p, [ctypes.c_double] * 4,
                         objc.objc_getClass(b"NSColor"), sel("colorWithSRGBRed:green:blue:alpha:"),
                         header.redF(), header.greenF(), header.blueF(), header.alphaF())
            call(None, [ctypes.c_bool], target, sel("setTitlebarAppearsTransparent:"), True)
            call(None, [ctypes.c_void_p], target, sel("setBackgroundColor:"), color)
            if hasattr(self, "_titlebar_separator_configured"):
                return
            try:
                call(None, [ctypes.c_long], target, sel("setTitlebarSeparatorStyle:"), 1)  # none
                self._titlebar_separator_configured = True
            except Exception:  # noqa: BLE001
                pass
        except Exception:  # noqa: BLE001
            pass

    def _native_titlebar_window(self):
        """返回 (ctypes, objc, call, sel, nsstring, NSWindow)；仅 macOS cocoa 可用。"""
        if sys.platform != "darwin":
            return None
        qt_app = QApplication.instance()
        if qt_app is None or qt_app.platformName() != "cocoa":
            return None
        bridge = _macos_objc_bridge()
        if bridge is None:
            return None
        import ctypes
        objc, call, sel, nsstring = bridge
        window = None
        try:
            view = int(self.winId())
            if view:
                window = call(ctypes.c_void_p, [], view, sel("window"))
        except Exception:  # noqa: BLE001
            window = None
        if not window:
            try:
                nsapp = call(ctypes.c_void_p, [], objc.objc_getClass(b"NSApplication"), sel("sharedApplication"))
                windows = call(ctypes.c_void_p, [], nsapp, sel("windows"))
                count = int(call(ctypes.c_ulong, [], windows, sel("count")))
                for index in range(count):
                    candidate = call(ctypes.c_void_p, [ctypes.c_ulong], windows,
                                     sel("objectAtIndex:"), index)
                    title_obj = call(ctypes.c_void_p, [], candidate, sel("title"))
                    if not title_obj:
                        continue
                    utf8 = call(ctypes.c_void_p, [], title_obj, sel("UTF8String"))
                    if utf8 and ctypes.c_char_p(utf8).value.decode("utf-8", "ignore") == self.windowTitle():
                        window = candidate
                        break
            except Exception:  # noqa: BLE001
                window = None
        if not window:
            return None
        return ctypes, objc, call, sel, nsstring, window

    def _native_ns_color(self, ctx, hex_color: str):
        """把十六进制颜色转为 NSColor。"""
        ctypes, objc, call, sel, nsstring, _window = ctx
        color = QColor(str(hex_color or "").strip())
        if not color.isValid():
            color = QColor("#000000")
        return call(ctypes.c_void_p, [ctypes.c_double] * 4,
                    objc.objc_getClass(b"NSColor"),
                    sel("colorWithSRGBRed:green:blue:alpha:"),
                    color.redF(), color.greenF(), color.blueF(), color.alphaF())

    def _native_set_layer(self, ctx, view, bg_color: str, border_color: str = "",
                          radius: float = 0.0, border_width: float = 0.0) -> None:
        """设置原生视图圆角背景与边框。"""
        ctypes, objc, call, sel, _nsstring, _window = ctx
        call(None, [ctypes.c_bool], view, sel("setWantsLayer:"), True)
        layer = call(ctypes.c_void_p, [], view, sel("layer"))
        if not layer:
            return
        bg_nscolor = self._native_ns_color(ctx, bg_color)
        bg_cgcolor = call(ctypes.c_void_p, [], bg_nscolor, sel("CGColor"))
        call(None, [ctypes.c_void_p], layer, sel("setBackgroundColor:"), bg_cgcolor)
        call(None, [ctypes.c_double], layer, sel("setCornerRadius:"), float(radius))
        call(None, [ctypes.c_bool], layer, sel("setMasksToBounds:"), True)
        call(None, [ctypes.c_double], layer, sel("setBorderWidth:"), float(border_width))
        if border_width > 0 and border_color:
            border_nscolor = self._native_ns_color(ctx, border_color)
            border_cgcolor = call(ctypes.c_void_p, [], border_nscolor, sel("CGColor"))
            call(None, [ctypes.c_void_p], layer, sel("setBorderColor:"), border_cgcolor)

    def _native_make_label(self, ctx, frame: _NSRect, text: str, color_hex: str,
                           font_size: float = 12.0, weight: float = 0.0, alignment: int = 0):
        ctypes, objc, call, sel, nsstring, _window = ctx
        field_cls = objc.objc_getClass(b"NSTextField")
        field = call(ctypes.c_void_p, [], field_cls, sel("alloc"))
        field = call(ctypes.c_void_p, [_NSRect], field, sel("initWithFrame:"), frame)
        call(None, [ctypes.c_bool], field, sel("setBordered:"), False)
        call(None, [ctypes.c_bool], field, sel("setDrawsBackground:"), False)
        call(None, [ctypes.c_bool], field, sel("setEditable:"), False)
        call(None, [ctypes.c_bool], field, sel("setSelectable:"), False)
        call(None, [ctypes.c_void_p], field, sel("setStringValue:"), nsstring(text))
        call(None, [ctypes.c_void_p], field, sel("setTextColor:"), self._native_ns_color(ctx, color_hex))
        font_cls = objc.objc_getClass(b"NSFont")
        font = None
        if weight and call(ctypes.c_bool, [ctypes.c_void_p], font_cls, sel("respondsToSelector:"),
                           sel("systemFontOfSize:weight:")):
            font = call(ctypes.c_void_p, [ctypes.c_double, ctypes.c_double], font_cls,
                        sel("systemFontOfSize:weight:"), float(font_size), float(weight))
        if not font:
            font = call(ctypes.c_void_p, [ctypes.c_double], font_cls,
                        sel("systemFontOfSize:"), float(font_size))
        if font:
            call(None, [ctypes.c_void_p], field, sel("setFont:"), font)
        call(None, [ctypes.c_long], field, sel("setAlignment:"), int(alignment))
        try:
            if call(ctypes.c_bool, [ctypes.c_void_p], field, sel("respondsToSelector:"),
                    sel("setLineBreakMode:")):
                call(None, [ctypes.c_long], field, sel("setLineBreakMode:"), 4)
                call(None, [ctypes.c_bool], field, sel("setUsesSingleLineMode:"), True)
        except Exception:  # noqa: BLE001
            pass
        return field

    def _native_make_image_view(self, ctx, frame: _NSRect, image=None):
        ctypes, objc, call, sel, _nsstring, _window = ctx
        cls = objc.objc_getClass(b"NSImageView")
        view = call(ctypes.c_void_p, [], cls, sel("alloc"))
        view = call(ctypes.c_void_p, [_NSRect], view, sel("initWithFrame:"), frame)
        if image:
            call(None, [ctypes.c_void_p], view, sel("setImage:"), image)
            call(None, [ctypes.c_long], view, sel("setImageScaling:"), 0)
        return view

    def _native_make_overlay_button(self, ctx, frame: _NSRect, target, action: str):
        ctypes, objc, call, sel, nsstring, _window = ctx
        cls = objc.objc_getClass(b"NSButton")
        button = call(ctypes.c_void_p, [], cls, sel("alloc"))
        button = call(ctypes.c_void_p, [_NSRect], button, sel("initWithFrame:"), frame)
        call(None, [ctypes.c_bool], button, sel("setBordered:"), False)
        call(None, [ctypes.c_void_p], button, sel("setTitle:"), nsstring(""))
        call(None, [ctypes.c_void_p], button, sel("setTarget:"), target)
        call(None, [ctypes.c_void_p], button, sel("setAction:"), sel(action))
        return button

    def _native_image_from_png(self, ctx, data: bytes,
                               size: Optional[tuple[float, float]] = None):
        ctypes, objc, call, sel, _nsstring, _window = ctx
        if not data:
            return None
        nsdata_cls = objc.objc_getClass(b"NSData")
        buf = ctypes.create_string_buffer(data, len(data))
        nsdata = call(ctypes.c_void_p, [ctypes.c_void_p, ctypes.c_ulong], nsdata_cls,
                      sel("dataWithBytes:length:"), buf, len(data))
        if not nsdata:
            return None
        image_cls = objc.objc_getClass(b"NSImage")
        image = call(ctypes.c_void_p, [], image_cls, sel("alloc"))
        image = call(ctypes.c_void_p, [ctypes.c_void_p], image, sel("initWithData:"), nsdata)
        if image and size:
            call(None, [_NSSize], image, sel("setSize:"), _NSSize(float(size[0]), float(size[1])))
        return image

    def _native_title_icon_name(self) -> str:
        key = self.current_key or ""
        name = f"nav_{key}_active.png"
        if not asset_path(name).is_file():
            fallback = {"codegen": "generate", "decode": "extract"}.get(key, "plugins")
            name = f"nav_{fallback}_active.png"
        return name

    def _native_title_png(self, width: int = 280) -> bytes:
        """把“当前导航图标 + 页面标题”绘制为高分辨率 PNG。"""
        pal = self.theme.palette
        width, height = max(90, int(width)), 24
        dpr = 2.0
        image = QImage(int(width * dpr), int(height * dpr), QImage.Format.Format_ARGB32_Premultiplied)
        image.setDevicePixelRatio(dpr)
        image.fill(Qt.GlobalColor.transparent)
        painter = QPainter(image)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)
        icon_size = 20.0
        nav_pixmap = tinted_pixmap(self._native_title_icon_name(),
                                   pal.get("nav_icon_active", "#1D2126"))
        if not nav_pixmap.isNull():
            painter.drawPixmap(QRectF(0, (height - icon_size) / 2.0, icon_size, icon_size),
                               nav_pixmap, QRectF(nav_pixmap.rect()))
        title_font = QFont()
        title_font.setPixelSize(15)
        title_font.setWeight(QFont.Weight.Bold)
        title_metrics = QFontMetrics(title_font)
        title = self.header_title.text().strip()
        x = icon_size + 8.0
        available = max(10.0, width - x)
        painter.setFont(title_font)
        painter.setPen(QColor(pal.get("text", "#1D2126")))
        elided = title_metrics.elidedText(title, Qt.TextElideMode.ElideRight, int(available))
        painter.drawText(QRectF(x, 0, available, height),
                         Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, elided)
        painter.end()
        data = QByteArray()
        buffer = QBuffer(data)
        buffer.open(QIODevice.OpenModeFlag.WriteOnly)
        image.save(buffer, "PNG")
        buffer.close()
        return bytes(data)

    def _native_icon_image(self, ctx, name: str, color_hex: str, size: float):
        pixmap = tinted_pixmap(name, color_hex)
        if pixmap.isNull():
            return None
        data = QByteArray()
        buffer = QBuffer(data)
        buffer.open(QIODevice.OpenModeFlag.WriteOnly)
        pixmap.save(buffer, "PNG")
        buffer.close()
        return self._native_image_from_png(ctx, bytes(data), (float(size), float(size)))

    def _native_chip_image(self, ctx):
        ctypes, objc, call, sel, nsstring, _window = ctx
        image_cls = objc.objc_getClass(b"NSImage")
        path = self.current_image_path
        image = None
        if path and Path(path).is_file():
            candidate = call(ctypes.c_void_p, [], image_cls, sel("alloc"))
            image = call(ctypes.c_void_p, [ctypes.c_void_p], candidate,
                         sel("initWithContentsOfFile:"), nsstring(str(path)))
        if not image:
            placeholder = asset_path("chip_placeholder.png")
            candidate = call(ctypes.c_void_p, [], image_cls, sel("alloc"))
            image = call(ctypes.c_void_p, [ctypes.c_void_p], candidate,
                         sel("initWithContentsOfFile:"), nsstring(str(placeholder)))
        if image:
            call(None, [_NSSize], image, sel("setSize:"), _NSSize(18.0, 18.0))
        return image

    def _open_current_image_from_titlebar(self) -> None:
        path = self.current_image_path
        if not path:
            return
        try:
            if not Path(path).is_file():
                return
            from .common import ImageViewerDialog
            ImageViewerDialog([path], 0, titles=[Path(path).name or path],
                              parent=self, config=self.config).exec()
        except Exception:  # noqa: BLE001
            pass

    def _install_native_sidebar_button(self) -> None:
        """macOS：在标题栏放置侧边栏/标题（左）与图片/状态/设置（右），隐藏内容头部。"""
        ctx = self._native_titlebar_window()
        if ctx is None:
            return
        if getattr(self, "_native_titlebar_views", None):
            self._update_native_sidebar_button()
            self._update_native_titlebar_layout()
            return
        ctypes, objc, call, sel, nsstring, window = ctx
        try:
            objc.objc_allocateClassPair.restype = ctypes.c_void_p
            objc.objc_allocateClassPair.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t]
            objc.class_addMethod.restype = ctypes.c_bool
            objc.class_addMethod.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_char_p]
            objc.objc_registerClassPair.restype = None
            objc.objc_registerClassPair.argtypes = [ctypes.c_void_p]
            target_cls = objc.objc_allocateClassPair(
                objc.objc_getClass(b"NSObject"), f"QcoreTitlebarTarget_{id(self):x}".encode(), 0)
            if not target_cls:
                return
            callbacks = []

            def _register(selector_name: str, handler) -> None:
                callback = ctypes.CFUNCTYPE(
                    None, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p)(handler)
                objc.class_addMethod(target_cls, sel(selector_name),
                                     ctypes.cast(callback, ctypes.c_void_p), b"v@:@")
                callbacks.append(callback)

            def _sidebar_click(_self, _cmd, _sender):
                try:
                    self.toggle_sidebar()
                except Exception:  # noqa: BLE001
                    pass

            def _settings_click(_self, _cmd, _sender):
                try:
                    self._select_tab("settings")
                except Exception:  # noqa: BLE001
                    pass

            def _chip_click(_self, _cmd, _sender):
                try:
                    self._open_current_image_from_titlebar()
                except Exception:  # noqa: BLE001
                    pass

            _register("sidebarToggleClicked:", _sidebar_click)
            _register("settingsClicked:", _settings_click)
            _register("chipClicked:", _chip_click)
            objc.objc_registerClassPair(target_cls)
            target = call(ctypes.c_void_p, [], target_cls, sel("alloc"))
            target = call(ctypes.c_void_p, [], target, sel("init"))
            if not target:
                return
            self._native_titlebar_callbacks = callbacks
            self._native_titlebar_target = target
            pal = self.theme.palette

            # 左侧：侧边栏切换按钮 + 当前导航图标/分类徽标/标题
            image_cls = objc.objc_getClass(b"NSImage")
            sidebar_icon_name = "icon_sidebar.png" if self._sidebar_collapsed else "icon_sidebar_expanded.png"
            candidate = call(ctypes.c_void_p, [], image_cls, sel("alloc"))
            sidebar_image = call(ctypes.c_void_p, [ctypes.c_void_p], candidate,
                                 sel("initWithContentsOfFile:"),
                                 nsstring(str(asset_path(sidebar_icon_name))))
            if not sidebar_image:
                return
            call(None, [ctypes.c_bool], sidebar_image, sel("setTemplate:"), True)
            call(None, [_NSSize], sidebar_image, sel("setSize:"), _NSSize(18.0, 18.0))
            nsbutton_cls = objc.objc_getClass(b"NSButton")
            sidebar_btn = call(ctypes.c_void_p, [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p],
                               nsbutton_cls, sel("buttonWithImage:target:action:"),
                               sidebar_image, target, sel("sidebarToggleClicked:"))
            if not sidebar_btn:
                return
            call(None, [ctypes.c_bool], sidebar_btn, sel("setBordered:"), False)
            call(None, [ctypes.c_long], sidebar_btn, sel("setImagePosition:"), 1)  # NSImageOnly
            call(None, [_NSRect], sidebar_btn, sel("setFrame:"), _NSRect(0, 0, 30, 28))

            nsview_cls = objc.objc_getClass(b"NSView")
            left_box = call(ctypes.c_void_p, [], nsview_cls, sel("alloc"))
            left_box = call(ctypes.c_void_p, [_NSRect], left_box, sel("initWithFrame:"), _NSRect(0, 0, 258, 28))
            call(None, [ctypes.c_void_p], left_box, sel("addSubview:"), sidebar_btn)
            title_view = self._native_make_image_view(ctx, _NSRect(34, 2, 220, 24))
            call(None, [ctypes.c_void_p], left_box, sel("addSubview:"), title_view)

            # 右侧：当前图片（紧凑圆角框）、任务状态与设置（无背景框、垂直对齐）
            chip_box = call(ctypes.c_void_p, [], nsview_cls, sel("alloc"))
            chip_box = call(ctypes.c_void_p, [_NSRect], chip_box, sel("initWithFrame:"), _NSRect(0, 3, 158, 22))
            chip_icon = self._native_make_image_view(ctx, _NSRect(0, 2, 18, 18))
            chip_label = self._native_make_label(
                ctx, _NSRect(22, 0, 136, 19), "当前图片：（未选择）", pal.get("muted", "#626A76"))
            chip_click = self._native_make_overlay_button(ctx, _NSRect(0, 0, 158, 22), target, "chipClicked:")
            for subview in (chip_icon, chip_label, chip_click):
                call(None, [ctypes.c_void_p], chip_box, sel("addSubview:"), subview)

            status_box = call(ctypes.c_void_p, [], nsview_cls, sel("alloc"))
            status_box = call(ctypes.c_void_p, [_NSRect], status_box, sel("initWithFrame:"), _NSRect(168, 3, 52, 22))
            status_label = self._native_make_label(
                ctx, _NSRect(0, 0, 52, 19), "● 就绪", pal.get("success", "#1D8F5A"),
                font_size=12.0, weight=0.23, alignment=1)
            call(None, [ctypes.c_void_p], status_box, sel("addSubview:"), status_label)

            settings_box = call(ctypes.c_void_p, [], nsview_cls, sel("alloc"))
            settings_box = call(ctypes.c_void_p, [_NSRect], settings_box,
                                sel("initWithFrame:"), _NSRect(230, 3, 56, 22))
            settings_icon = self._native_make_image_view(ctx, _NSRect(1, 3.5, 15, 15))
            settings_label = self._native_make_label(
                ctx, _NSRect(20, 0, 34, 19), "设置", pal.get("text", "#1D2126"),
                font_size=12.0, weight=0.23)
            settings_click = self._native_make_overlay_button(ctx, _NSRect(0, 0, 56, 22),
                                                              target, "settingsClicked:")
            for subview in (settings_icon, settings_label, settings_click):
                call(None, [ctypes.c_void_p], settings_box, sel("addSubview:"), subview)

            right_box = call(ctypes.c_void_p, [], nsview_cls, sel("alloc"))
            right_box = call(ctypes.c_void_p, [_NSRect], right_box,
                             sel("initWithFrame:"), _NSRect(0, 0, NATIVE_TITLEBAR_RIGHT_WIDTH, 28))
            for subview in (chip_box, status_box, settings_box):
                call(None, [ctypes.c_void_p], right_box, sel("addSubview:"), subview)

            vc_cls = objc.objc_getClass(b"NSTitlebarAccessoryViewController")
            left_vc = call(ctypes.c_void_p, [], vc_cls, sel("alloc"))
            left_vc = call(ctypes.c_void_p, [], left_vc, sel("init"))
            call(None, [ctypes.c_void_p], left_vc, sel("setView:"), left_box)
            call(None, [ctypes.c_long], left_vc, sel("setLayoutAttribute:"), 5)  # leading
            call(None, [ctypes.c_void_p], window, sel("addTitlebarAccessoryViewController:"), left_vc)

            right_vc = call(ctypes.c_void_p, [], vc_cls, sel("alloc"))
            right_vc = call(ctypes.c_void_p, [], right_vc, sel("init"))
            call(None, [ctypes.c_void_p], right_vc, sel("setView:"), right_box)
            call(None, [ctypes.c_long], right_vc, sel("setLayoutAttribute:"), 6)  # trailing
            call(None, [ctypes.c_void_p], window, sel("addTitlebarAccessoryViewController:"), right_vc)

            try:
                call(None, [ctypes.c_long], window, sel("setTitleVisibility:"), 1)  # 隐藏居中标题
            except Exception:  # noqa: BLE001
                pass

            self._native_titlebar_views = {
                "left_box": left_box,
                "sidebar_btn": sidebar_btn,
                "title_view": title_view,
                "title_width": 220,
                "right_box": right_box,
                "chip_box": chip_box,
                "chip_icon": chip_icon,
                "chip_label": chip_label,
                "chip_click": chip_click,
                "status_box": status_box,
                "status_label": status_label,
                "settings_box": settings_box,
                "settings_icon": settings_icon,
                "settings_label": settings_label,
                "settings_click": settings_click,
            }
            self._native_sidebar_button = sidebar_btn
            self._native_sidebar_accessory = left_vc
            self._native_titlebar_right_accessory = right_vc
            self._native_sidebar_window = window
            if hasattr(self, "sidebar_toggle_btn"):
                self.sidebar_toggle_btn.hide()
            if hasattr(self, "header"):
                self.header.hide()
            self._update_native_sidebar_button()
            self._update_native_titlebar_layout()
            QTimer.singleShot(0, self._update_native_titlebar_layout)
        except Exception:  # noqa: BLE001
            pass

    def _update_native_sidebar_button(self) -> None:
        button = getattr(self, "_native_sidebar_button", None)
        if not button:
            return
        bridge = _macos_objc_bridge()
        if bridge is None:
            return
        objc, call, sel, nsstring = bridge
        try:
            label = "展开侧边栏" if self._sidebar_collapsed else "收起侧边栏"
            call(None, [ctypes.c_void_p], button, sel("setToolTip:"), nsstring(f"{label}（Ctrl+B）"))
            call(None, [ctypes.c_void_p], button, sel("setAccessibilityLabel:"), nsstring(label))
            icon_name = "icon_sidebar.png" if self._sidebar_collapsed else "icon_sidebar_expanded.png"
            image_cls = objc.objc_getClass(b"NSImage")
            candidate = call(ctypes.c_void_p, [], image_cls, sel("alloc"))
            image = call(ctypes.c_void_p, [ctypes.c_void_p], candidate,
                         sel("initWithContentsOfFile:"), nsstring(str(asset_path(icon_name))))
            if image:
                call(None, [ctypes.c_bool], image, sel("setTemplate:"), True)
                call(None, [_NSSize], image, sel("setSize:"), _NSSize(18.0, 18.0))
                call(None, [ctypes.c_void_p], button, sel("setImage:"), image)
            if call(ctypes.c_bool, [ctypes.c_void_p], button, sel("respondsToSelector:"),
                    sel("setContentTintColor:")):
                color = QColor(self.theme.palette.get("sidebar_text", "#1D2126"))
                nscolor = call(ctypes.c_void_p, [ctypes.c_double] * 4,
                               objc.objc_getClass(b"NSColor"),
                               sel("colorWithSRGBRed:green:blue:alpha:"),
                               color.redF(), color.greenF(), color.blueF(), color.alphaF())
                call(None, [ctypes.c_void_p], button, sel("setContentTintColor:"), nscolor)
        except Exception:  # noqa: BLE001
            pass

    def _update_native_titlebar_layout(self) -> None:
        """按侧边栏当前宽度摆放原生标题栏左侧按钮与标题。"""
        views = getattr(self, "_native_titlebar_views", None)
        if not views:
            return
        ctx = self._native_titlebar_window()
        if ctx is None:
            return
        ctypes, objc, call, sel, nsstring, window = ctx
        try:
            left_box = views["left_box"]
            sidebar_btn = views["sidebar_btn"]
            title_view = views["title_view"]
            bounds = call(_NSRect, [], left_box, sel("bounds"))
            win_rect = call(_NSRect, [_NSRect, ctypes.c_void_p], left_box,
                            sel("convertRect:toView:"), bounds, None)
            origin_x = float(win_rect.x)
            if not (0.0 < origin_x < 200.0):
                origin_x = float(getattr(self, "_native_titlebar_origin_x", 84.0))
            else:
                self._native_titlebar_origin_x = origin_x
            expanded = not self._sidebar_collapsed
            if expanded:
                sizes = self.splitter.sizes()
                sidebar_right = float(sizes[0]) if sizes and sizes[0] > 0 else float(self._sidebar_width)
                sidebar_right = max(float(SIDEBAR_MIN_WIDTH), min(float(SIDEBAR_MAX_WIDTH), sidebar_right))
                local_btn_x = max(0.0, sidebar_right - NATIVE_TITLEBAR_MARGIN
                                  - NATIVE_TITLEBAR_BUTTON_WIDTH - origin_x)
                local_title_x = max(
                    local_btn_x + NATIVE_TITLEBAR_BUTTON_WIDTH + NATIVE_TITLEBAR_MARGIN,
                    sidebar_right + NATIVE_TITLEBAR_MARGIN - origin_x,
                )
            else:
                local_btn_x = 0.0
                local_title_x = NATIVE_TITLEBAR_BUTTON_WIDTH + 6.0
            title_abs_x = origin_x + local_title_x
            available = (float(self.width()) - title_abs_x - NATIVE_TITLEBAR_RIGHT_WIDTH
                         - NATIVE_TITLEBAR_MARGIN)
            title_w = max(80.0, min(220.0, available))
            call(None, [_NSRect], sidebar_btn, sel("setFrame:"),
                 _NSRect(local_btn_x, 0.0, NATIVE_TITLEBAR_BUTTON_WIDTH, 28.0))
            call(None, [_NSRect], title_view, sel("setFrame:"),
                 _NSRect(local_title_x, 2.0, title_w, 24.0))
            call(None, [_NSRect], left_box, sel("setFrame:"),
                 _NSRect(0.0, 0.0, local_title_x + title_w + 4.0, 28.0))
            views["title_width"] = int(round(title_w))
            self._update_native_titlebar()
        except Exception:  # noqa: BLE001
            pass

    def _update_native_titlebar(self) -> None:
        """同步原生标题栏中的图标/标题、当前图片、任务状态与设置按钮配色。"""
        views = getattr(self, "_native_titlebar_views", None)
        if not views:
            return
        ctx = self._native_titlebar_window()
        if ctx is None:
            return
        ctypes, objc, call, sel, nsstring, window = ctx
        try:
            pal = self.theme.palette
            title_w = int(views.get("title_width", 220))
            title_image = self._native_image_from_png(
                ctx, self._native_title_png(title_w), (float(title_w), 24.0))
            if title_image:
                call(None, [ctypes.c_void_p], views["title_view"], sel("setImage:"), title_image)
            desc = self.header_desc.text().strip()
            title = self.header_title.text().strip()
            call(None, [ctypes.c_void_p], views["title_view"], sel("setToolTip:"),
                 nsstring(desc or title))

            call(None, [ctypes.c_void_p], views["chip_label"], sel("setTextColor:"),
                 self._native_ns_color(ctx, pal.get("muted", "#626A76")))
            chip_image = self._native_chip_image(ctx)
            if chip_image:
                call(None, [ctypes.c_void_p], views["chip_icon"], sel("setImage:"), chip_image)
            path = self.current_image_path
            if path:
                name = Path(path).name or path
                short = name if len(name) <= 15 else name[:7] + "…" + name[-7:]
                chip_text = f"当前图片：{short}"
            else:
                chip_text = "当前图片：（未选择）"
            call(None, [ctypes.c_void_p], views["chip_label"], sel("setStringValue:"), nsstring(chip_text))
            # 去除背景框并让当前图片区域按内容自适应宽度，最大宽度保持 158pt。
            call(None, [], views["chip_label"], sel("sizeToFit"))
            fitted = call(_NSRect, [], views["chip_label"], sel("frame"))
            icon_x, icon_size, gap = 0.0, 18.0, 4.0
            label_x = icon_x + icon_size + gap
            max_chip_w = 158.0
            max_label_w = max_chip_w - label_x
            label_w = max(20.0, min(max_label_w, float(fitted.width)))
            chip_w = max(40.0, min(max_chip_w, label_x + label_w))
            chip_x = max_chip_w - chip_w
            call(None, [_NSRect], views["chip_box"], sel("setFrame:"),
                 _NSRect(chip_x, 3.0, chip_w, 22.0))
            call(None, [_NSRect], views["chip_icon"], sel("setFrame:"),
                 _NSRect(icon_x, 2.0, icon_size, icon_size))
            call(None, [_NSRect], views["chip_label"], sel("setFrame:"),
                 _NSRect(label_x, 0.0, label_w, 19.0))
            call(None, [_NSRect], views["chip_click"], sel("setFrame:"),
                 _NSRect(0.0, 0.0, chip_w, 22.0))
            call(None, [ctypes.c_bool], views["chip_box"], sel("setHidden:"),
                 not self._tab_uses_current_image(self.current_key))
            chip_tip = f"{path}\n点击查看大图" if path else ""
            call(None, [ctypes.c_void_p], views["chip_click"], sel("setToolTip:"), nsstring(chip_tip))

            state = str(self.task_badge.property("state") or "success")
            fg_key = {
                "success": "success",
                "warning": "warning",
                "error": "error",
            }.get(state, "accent")
            call(None, [ctypes.c_void_p], views["status_label"], sel("setTextColor:"),
                 self._native_ns_color(ctx, pal.get(fg_key, pal.get("accent", "#2F6FED"))))
            call(None, [ctypes.c_void_p], views["status_label"], sel("setStringValue:"),
                 nsstring(self.task_badge.text() or "● 就绪"))

            gear = self._native_icon_image(ctx, "nav_settings.png", pal.get("nav_icon", "#626A76"), 15.0)
            if gear:
                call(None, [ctypes.c_void_p], views["settings_icon"], sel("setImage:"), gear)
            call(None, [ctypes.c_void_p], views["settings_label"], sel("setTextColor:"),
                 self._native_ns_color(ctx, pal.get("text", "#1D2126")))
            call(None, [ctypes.c_void_p], views["settings_click"], sel("setToolTip:"),
                 nsstring("打开设置"))
        except Exception:  # noqa: BLE001
            pass

    def _nav_icon(self, key: str):
        pal = self.theme.palette
        return nav_icon(key, pal.get("nav_icon", ""), pal.get("nav_icon_active", ""))

    def _update_theme_button(self) -> None:
        if hasattr(self, "theme_btn"):
            dark = self.theme.name == "dark"
            self.theme_btn.setText("切换到浅色主题" if dark else "切换到深色主题")
            self.theme_btn.setIcon(self._themed_icon("theme_sun.png" if dark else "theme_moon.png", "theme_icon"))
            self.theme_btn.setIconSize(QSize(16, 16))
        if hasattr(self, "settings_btn"):
            self.settings_btn.setIcon(self._nav_icon("settings"))
        self._update_sidebar_toggle()
        for key, button in self.nav_buttons.items():
            button.setIcon(self._nav_icon(key))
        self._apply_native_titlebar_theme()
        self._update_native_titlebar()

    # ------------------------------------------------------------------ 当前图片
    def clear_current_image(self, if_path: Optional[str] = None) -> None:
        """清除顶部“当前图片”；传入 if_path 时仅当当前图片与该路径一致才清除。"""
        if if_path is not None:
            current = self.current_image_path
            if not current:
                return
            try:
                same = Path(current).resolve() == Path(if_path).resolve()
            except OSError:
                same = current == str(if_path)
            if not same:
                return
        self.current_image_path = None
        self.current_chip.set_image("")
        self._update_native_titlebar()

    def set_current_image(self, path: str) -> None:
        if not path:
            return
        self.current_image_path = str(Path(path).resolve()) if Path(path).exists() else str(path)
        self.current_chip.set_image(self.current_image_path)
        self._update_native_titlebar()
        self.emit("image_loaded", self.current_image_path)
        for key, tab in self.tab_instances.items():
            if key == self.current_key:
                continue
            if hasattr(tab, "on_current_image_changed"):
                try:
                    tab.on_current_image_changed(self.current_image_path)
                except Exception:  # noqa: BLE001
                    pass

    # ------------------------------------------------------------------ 后台任务
    def run_task(self, title: str, worker: Callable[[], Any],
                 on_success: Optional[Callable[[Any], None]] = None,
                 on_error: Optional[Callable[[Exception, str], None]] = None,
                 cancelable: bool = True) -> bool:
        if self.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return False
        self.busy = True
        self.cancel_event.clear()
        self.progress.setValue(0)
        self.status_label.setText(f"{title}中…")
        self._set_task_badge(f"● {title}", "warning")
        set_active(self.cancel_btn, bool(cancelable))
        thread = TaskThread(worker, self)
        self._thread = thread
        thread.succeeded.connect(lambda result, t=title, cb=on_success: self._on_task_success(t, cb, result))
        thread.failed.connect(lambda exc, tb, t=title, cb=on_error: self._on_task_failed(t, cb, exc, tb))
        thread.finished.connect(thread.deleteLater)
        thread.start()
        self.emit("task_started", title)
        return True

    def _reset_task_state(self) -> None:
        self.busy = False
        set_active(self.cancel_btn, False)
        self.progress.setValue(0)
        self._set_task_badge("● 就绪", "success")
        self._thread = None

    def _set_task_badge(self, text: str, state: str = "success") -> None:
        self.task_badge.setText(text)
        self.task_badge.setProperty("state", state)
        self._restyle(self.task_badge)
        self._update_native_titlebar()

    @staticmethod
    def _restyle(widget: QWidget) -> None:
        try:
            widget.style().unpolish(widget)
            widget.style().polish(widget)
        except Exception:  # noqa: BLE001
            pass

    def _on_task_success(self, title: str, callback: Optional[Callable[[Any], None]], result: Any) -> None:
        self._reset_task_state()
        self.status_label.setText(f"{title}完成")
        if callback is not None:
            try:
                callback(result)
            except Exception as exc:  # noqa: BLE001
                self.log(f"{title}结果处理失败：{exc}\n{traceback.format_exc()}")
                self.toast(f"{title}结果处理失败：{exc}", "error")
        self.emit("task_finished", title, True)

    def _on_task_failed(self, title: str, callback: Optional[Callable[[Exception, str], None]],
                        exc: Exception, tb: str) -> None:
        self._reset_task_state()
        message = getattr(exc, "message", str(exc))
        self.status_label.setText(f"{title}失败")
        self.log(f"{title}失败：{message}\n{tb}")
        if callback is not None:
            try:
                callback(exc, tb)
            except Exception:  # noqa: BLE001
                self.log(f"{title}错误回调异常：{traceback.format_exc()}")
        else:
            self.toast(f"{title}失败：{message}", "error")
        self.emit("task_finished", title, False)

    def cancel_current(self) -> None:
        if not self.busy:
            return
        self.cancel_event.set()
        set_active(self.cancel_btn, False)
        self.status_label.setText("正在取消任务…")
        self.log("已请求取消当前任务")

    def emit(self, event: str, *args, **kwargs) -> None:
        manager = getattr(self, "plugins", None)
        if manager is not None:
            try:
                manager.emit(event, *args, **kwargs)
            except Exception:  # noqa: BLE001
                pass

    # ------------------------------------------------------------------ 拖拽与快捷键
    def dragEnterEvent(self, event) -> None:  # noqa: N802
        if event.mimeData().hasUrls():
            event.acceptProposedAction()
        else:
            event.ignore()

    def dropEvent(self, event) -> None:  # noqa: N802
        paths = [url.toLocalFile() for url in event.mimeData().urls() if url.isLocalFile()]
        if paths and self._on_drop_paths(paths):
            event.acceptProposedAction()
        else:
            event.ignore()

    def _on_drop_paths(self, paths: list[str]) -> bool:
        cleaned = [str(Path(p).expanduser()) for p in paths if p]
        if not cleaned:
            return False
        dirs = [p for p in cleaned if Path(p).is_dir()]
        files = [p for p in cleaned if Path(p).is_file()]
        if dirs:
            if self.current_key != "batch":
                self._select_tab("batch")
            batch = self.tab_instances.get("batch")
            if batch is not None and hasattr(batch, "on_drop_paths"):
                return bool(batch.on_drop_paths(cleaned))
            return False
        valid = [p for p in cleaned if Path(p).exists()]
        if not valid:
            return False
        tab = self.tab_instances.get(self.current_key or "")
        if tab is not None and hasattr(tab, "on_drop_paths"):
            try:
                if tab.on_drop_paths(valid):
                    return True
            except Exception:  # noqa: BLE001
                pass
        images = [p for p in valid if is_image_path(p)]
        if not images:
            return False
        if self.current_key == "generate":
            gen = self.tab_instances["generate"]
            gen.on_drop_paths([images[0]])
            return True
        if self.current_key in ("extract", "attack", "recovery"):
            self.tab_instances[self.current_key].on_drop_paths([images[0]])
            return True
        if self.current_key == "blind":
            self.tab_instances["blind"].on_drop_paths([images[0]])
            return True
        self._select_tab("batch")
        batch = self.tab_instances["batch"]
        return bool(batch.on_drop_paths(images))

    def _on_primary_shortcut(self) -> None:
        tab = self.tab_instances.get(self.current_key or "")
        action = getattr(tab, "primary_action", None)
        if callable(action):
            action()

    def _on_focus_path_shortcut(self) -> None:
        tab = self.tab_instances.get(self.current_key or "")
        if tab is not None and hasattr(tab, "focus_primary_path"):
            tab.focus_primary_path()

    # ------------------------------------------------------------------ 关闭
    def _on_close(self) -> None:
        self._closing = True
        try:
            self.config.set("last_tab", self.current_key or "generate")
            self.config.set("theme", self.theme.name)
            geo = bytes(self.saveGeometry().toHex()).decode("ascii")
            self.config.set("geometry", geo)
            self._sidebar_save_timer.stop()
            if not self._sidebar_collapsed:
                sizes = self.splitter.sizes()
                if len(sizes) >= 2 and sizes[0] >= SIDEBAR_MIN_WIDTH:
                    self._sidebar_width = self._clamp_sidebar_width(sizes[0])
            self.config.update_section(
                "layout",
                sidebar_width=self._sidebar_width,
                sidebar_collapsed=self._sidebar_collapsed,
                nav_collapsed_groups=self._nav_group_collapsed_list(),
            )
        except Exception:  # noqa: BLE001
            pass
        if self.busy:
            self.cancel_event.set()
            thread = self._thread
            if thread is not None:
                try:
                    thread.wait(1500)
                except Exception:  # noqa: BLE001
                    pass
        for key, tab in list(self.tab_instances.items()):
            try:
                if hasattr(tab, "on_close"):
                    tab.on_close()
            except Exception:  # noqa: BLE001
                pass
        # 必须在各页签 on_close 写入配置后再统一保存，否则生成/批量/接口页参数会丢失。
        try:
            self.config.save()
        except Exception:  # noqa: BLE001
            pass
        self.close()

    def closeEvent(self, event) -> None:  # noqa: N802
        if not self._closing:
            self._on_close()
            event.ignore()
            return
        event.accept()


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Qcore 工具集图形界面（PySide6）")
    parser.add_argument("--theme", choices=["light", "dark"], default=None, help="启动主题（默认读取配置）")
    parser.add_argument("--tab", default=None, help="启动时打开的页签 key，例如 generate / extract / api")
    parser.add_argument("--plugin-dir", action="append", default=[], help="额外插件目录（可重复）")
    parser.add_argument("--config", default=None, help="配置文件路径")
    parser.add_argument("--version", action="store_true", help="打印版本后退出")
    args = parser.parse_args(argv)
    if args.version:
        from .. import __version__
        print(f"qcore-toolkit-gui {__version__}")
        return 0
    app = QApplication.instance() or QApplication(sys.argv[:1])
    apply_application_icon(app)
    window = WatermarkApp(theme_name=args.theme, plugin_dirs=args.plugin_dir,
                          initial_tab=args.tab, config_path=args.config)
    window.show()
    return int(app.exec())
