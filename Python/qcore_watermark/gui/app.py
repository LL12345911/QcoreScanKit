"""QcoreScanKit 图片水印跨平台图形界面主窗口。"""

from __future__ import annotations

import argparse
import queue
import sys
import threading
import traceback
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Optional

import tkinter as tk
from tkinter import messagebox, ttk

from .common import (
    ThemeManager, copy_to_clipboard, enable_drag_drop, enable_file_drop_tree,
    is_image_path, middle_ellipsis, open_path_external,
)
from .config import GuiConfig, set_active_config
from .plugins import PluginAPI, PluginManager
from .tab_about import AboutTab
from .tab_api import ApiBatchTab
from .tab_attack import AttackTab
from .tab_batch import BatchTab
from .tab_blind import BlindTab
from .tab_capacity import CapacityTab
from .tab_console import ConsoleTab
from .tab_extract import ExtractTab
from .tab_generate import GenerateTab
from .tab_plugins import PluginsTab
from .tab_recovery import RecoveryTab

BUILTIN_TABS = [
    ("generate", "生成水印", GenerateTab, "将隐藏水印嵌入默认载体或已有图片，并可复制 Python/CLI 代码"),
    ("extract", "提取水印", ExtractTab, "自动 / 仅盲水印 / 仅 DCT 提取隐藏水印并保存结果"),
    ("blind", "盲水印 / 自由水印", BlindTab, "固定帧盲水印与自由字符串/比特流/水印图片"),
    ("batch", "批量处理", BatchTab, "批量提取或生成水印，支持目录递归、进度取消与导出"),
    ("api", "接口批量提取", ApiBatchTab, "请求接口自动遍历分页，或直接粘贴 URL 文本，解析多个图片地址并批量提取水印"),
    ("attack", "攻击模拟", AttackTab, "模拟裁剪、缩放、旋转、遮挡、噪声等攻击并验证提取"),
    ("recovery", "几何恢复", RecoveryTab, "无原图裁剪自动恢复、缩放+旋转联合搜索、旋转/透视恢复与原图+模板匹配"),
    ("capacity", "容量与 JSON", CapacityTab, "按像素尺寸计算容量并规范化/裁剪上传元数据 JSON"),
    ("plugins", "插件中心", PluginsTab, "管理插件目录、自定义工具/页签/钩子与示例插件"),
    ("console", "脚本控制台", ConsoleTab, "内置核心模块命名空间的 Python 脚本执行环境"),
    ("about", "设置与关于", AboutTab, "界面设置、环境自检、功能概览与插件开发说明"),
]

TAB_GROUPS = {
    "generate": "核心工具",
    "extract": "核心工具",
    "blind": "核心工具",
    "batch": "核心工具",
    "api": "核心工具",
    "attack": "分析与恢复",
    "recovery": "分析与恢复",
    "capacity": "分析与恢复",
    "plugins": "扩展",
    "console": "扩展",
    "about": "扩展",
}


class WatermarkApp:
    """图形界面主应用：侧边栏导航 + 页签内容 + 日志/状态栏 + 后台任务。"""

    def __init__(self, root: tk.Tk, theme_name: Optional[str] = None,
                 plugin_dirs: Optional[list[str]] = None, initial_tab: Optional[str] = None,
                 default_plugin_dir: Optional[str] = None,
                 config_path: Optional[str] = None):
        self.root = root
        self.config = GuiConfig(config_path)
        set_active_config(self.config)
        if theme_name is None:
            theme_name = self.config.get("theme", "light")
        self.root.title("QcoreScanKit 图片水印工具")
        try:
            sw, sh = self.root.winfo_screenwidth(), self.root.winfo_screenheight()
        except tk.TclError:
            sw, sh = 1440, 900
        win_w = max(1180, min(1440, sw - 120))
        win_h = max(760, min(920, sh - 140))
        win_x = max(20, (sw - win_w) // 2)
        win_y = max(30, (sh - win_h) // 2 - 20)
        self.root.geometry(f"{win_w}x{win_h}+{win_x}+{win_y}")
        self.root.minsize(1180, 760)
        saved_geometry = self.config.get("geometry", "")
        if isinstance(saved_geometry, str) and saved_geometry.strip():
            try:
                self.root.geometry(saved_geometry)
            except tk.TclError:
                pass
        self.theme = ThemeManager(root, theme_name)

        self.current_image_path: Optional[str] = None
        self.busy = False
        self.cancel_event = threading.Event()
        self._queue: "queue.Queue[tuple]" = queue.Queue()
        self._task_serial = 0
        self._closing = False
        self._refreshing_plugins = False
        self._toast_label: Optional[tk.Label] = None
        self._toast_after: Optional[str] = None
        self._toast_kind = "info"
        self._hovered_nav: Optional[str] = None
        self._geometry_job: Optional[str] = None
        self._drag_drop_enabled = False
        self._drop_hide_job: Optional[str] = None

        self.tab_instances: dict[str, Any] = {}
        self.tab_widgets: dict[str, Any] = {}
        self.tab_titles: dict[str, str] = {}
        self.tab_descriptions: dict[str, str] = {}
        self.nav_buttons: dict[str, tk.Button] = {}
        self.plugin_tab_frames: list[tk.Widget] = []
        self.current_key: Optional[str] = None
        self.current_frame: Optional[tk.Widget] = None
        self._plugin_summary_var: Optional[tk.StringVar] = None

        self._build_layout()
        self.plugins = PluginManager(self, plugin_dirs, default_plugin_dir)
        self.plugins.load_all()
        self._build_builtin_tabs()
        self.refresh_plugins_ui()
        self._setup_drag_drop()

        target = initial_tab or self.config.get("last_tab", "generate")
        if target not in self.tab_instances:
            target = "generate" if "generate" in self.tab_instances else next(iter(self.tab_instances))
        self._select_tab(target)
        self.refresh_theme()

        self.root.protocol("WM_DELETE_WINDOW", self._on_close)
        self.root.bind("<Configure>", self._on_root_configure)
        for sequence in ("<Command-Return>", "<Control-Return>"):
            self.root.bind(sequence, self._on_primary_shortcut)
        for sequence in ("<Command-l>", "<Control-l>"):
            self.root.bind(sequence, self._on_focus_path_shortcut)
        self.root.after(80, self._poll_queue)
        self.emit("app_ready")
        self.log("欢迎使用 QcoreScanKit 图片水印图形界面。左侧选择功能页，所有耗时操作均在后台线程执行。")

    # ------------------------------------------------------------------ 界面骨架
    def _build_layout(self) -> None:
        pal = self.theme.palette
        self.root.columnconfigure(1, weight=1)
        self.root.rowconfigure(0, weight=1)

        # 左侧导航
        self.sidebar = tk.Frame(self.root, width=236, bg=pal["sidebar"])
        self.sidebar.grid(row=0, column=0, sticky="ns")
        self.sidebar.grid_propagate(False)
        self.theme.register(self.sidebar, "sidebar")

        title = tk.Label(self.sidebar, text="QcoreScanKit", font=(self.theme.ui_font, 20, "bold"),
                         anchor="w", padx=18, pady=0)
        self.theme.register(title, "sidebar_text")
        title.pack(fill="x", pady=(22, 0))
        sub = tk.Label(self.sidebar, text="图片水印工具 · Python GUI", font=(self.theme.ui_font, 11),
                       anchor="w", padx=18)
        self.theme.register(sub, "sidebar_muted")
        sub.pack(fill="x", pady=(3, 16))

        bottom = tk.Frame(self.sidebar)
        self.theme.register(bottom, "sidebar")
        bottom.pack(side="bottom", fill="x", padx=12, pady=12)
        self.theme_btn = tk.Label(bottom, text="切换到深色主题", anchor="w", padx=10, pady=8,
                                  cursor="hand2", font=(self.theme.ui_font, 12))
        self.theme.register(self.theme_btn, "sidebar_text")
        self.theme_btn.pack(fill="x")
        self.theme_btn.bind("<Button-1>", lambda _e: self.toggle_theme())
        self.theme_btn.bind("<Enter>", lambda _e: self.theme_btn.configure(bg=self.theme.palette["sidebar_hover"]))
        self.theme_btn.bind("<Leave>", lambda _e: self.theme_btn.configure(bg=self.theme.palette["sidebar"]))
        from .. import __version__
        ver = tk.Label(bottom, text=f"v{__version__}  ·  跨平台水印工具", font=(self.theme.ui_font, 10), anchor="w")
        self.theme.register(ver, "sidebar_muted")
        ver.pack(fill="x", padx=4, pady=(8, 0))
        self._plugin_summary_var = tk.StringVar(value="插件：0 个 · 工具 0 个")
        plugin_summary = tk.Label(bottom, textvariable=self._plugin_summary_var,
                                  font=(self.theme.ui_font, 10), anchor="w")
        self.theme.register(plugin_summary, "sidebar_muted")
        plugin_summary.pack(fill="x", padx=4, pady=(3, 0))

        self.nav_frame = tk.Frame(self.sidebar)
        self.theme.register(self.nav_frame, "sidebar")
        self.nav_frame.pack(side="top", fill="both", expand=True, padx=10, pady=(0, 4))
        self._nav_group = None
        self.plugin_nav_holder = tk.Frame(self.nav_frame)
        self.theme.register(self.plugin_nav_holder, "sidebar")
        self.plugin_nav_holder.pack(fill="x", pady=(6, 0))

        # 右侧主区域
        self.main = ttk.Frame(self.root)
        self.main.grid(row=0, column=1, sticky="nsew")

        header = ttk.Frame(self.main, padding=(24, 10, 24, 8))
        header.pack(side="top", fill="x")
        left = ttk.Frame(header)
        left.pack(side="left", fill="x", expand=True)
        self.header_title = ttk.Label(left, text="", style="HeaderTitle.TLabel")
        self.header_title.pack(anchor="w")
        self.header_desc = ttk.Label(left, text="", style="HeaderDesc.TLabel")
        self.header_desc.pack(anchor="w", pady=(2, 0))

        header_right = ttk.Frame(header)
        header_right.pack(side="right", anchor="ne", padx=(14, 0))
        self.task_badge = ttk.Label(header_right, text="● 就绪", style="StatusIdle.TLabel")
        self.task_badge.pack(side="right", padx=(10, 0))
        self.settings_btn = ttk.Button(header_right, text="设置", style="Small.TButton",
                                       command=lambda: self._select_tab("about"))
        self.settings_btn.pack(side="right", padx=(8, 0))
        self.current_image_var = tk.StringVar(value="当前图片：（未选择）")
        # 固定宽度：切换当前图片时右侧按钮与状态徽标不来回横向移动。
        self.current_image_label = ttk.Label(header_right, textvariable=self.current_image_var,
                                             style="Muted.TLabel", width=20, anchor="e")
        self.current_image_label.pack(side="right", padx=(0, 8))

        # 底部状态栏
        status = ttk.Frame(self.main, padding=(24, 6, 24, 8))
        status.pack(side="bottom", fill="x")
        self.status_var = tk.StringVar(value="就绪")
        ttk.Label(status, textvariable=self.status_var, style="Muted.TLabel").pack(side="left")
        self.cancel_btn = ttk.Button(status, text="取消任务", style="Small.TButton", state="disabled",
                                     command=self.cancel_current)
        self.cancel_btn.pack(side="right")
        self.progress = ttk.Progressbar(status, mode="determinate", maximum=100, length=240)
        self.progress.pack(side="right", padx=(0, 12))
        self.log_copy_btn = ttk.Button(status, text="复制日志", style="Small.TButton", command=self._copy_log)
        self.log_clear_btn = ttk.Button(status, text="清空日志", style="Small.TButton", command=self._clear_log)
        self.log_toggle_btn = ttk.Button(status, text="▸ 运行日志", style="Small.TButton",
                                         command=self._toggle_log)
        self.log_toggle_btn.pack(side="right", padx=(0, 6))

        # 底部可折叠日志面板（默认收起并完全隐藏，日志开关放在状态栏）
        self.log_wrap = ttk.Frame(self.main, padding=(24, 0, 24, 0))
        self.log_box = ttk.Labelframe(self.log_wrap, text="运行日志", padding=(10, 6))
        self.log_box.pack(fill="x")
        self.log_expanded = False
        self.log_text_wrap = ttk.Frame(self.log_box)
        self.log_text = tk.Text(self.log_text_wrap, height=6, width=24, wrap="word", bd=0, padx=10, pady=8, state="disabled")
        self.theme.register(self.log_text, "log")
        log_scroll = ttk.Scrollbar(self.log_text_wrap, orient="vertical", command=self.log_text.yview)
        self.log_text.configure(yscrollcommand=log_scroll.set)
        self.log_text.pack(side="left", fill="both", expand=True)
        log_scroll.pack(side="right", fill="y")

        # 内容区
        self.content = ttk.Frame(self.main)
        self.content.pack(side="top", fill="both", expand=True)

    # ------------------------------------------------------------------ 文件拖拽
    def _setup_drag_drop(self) -> bool:
        """启用窗口级文件/目录拖拽（tkinterdnd2 + tkdnd）。"""
        try:
            if not enable_drag_drop(self.root):
                self._drag_drop_enabled = False
                return False
            count = enable_file_drop_tree(
                self.root, self._on_drop_paths,
                on_enter=self._drop_enter, on_leave=self._drop_leave,
                recursive=True,
            )
            self._drag_drop_enabled = count > 0
        except Exception as exc:  # noqa: BLE001
            self._drag_drop_enabled = False
            self.log(f"初始化文件拖拽失败：{exc}")
        return self._drag_drop_enabled

    def _cancel_drop_hide(self) -> None:
        if self._drop_hide_job is not None:
            try:
                self.root.after_cancel(self._drop_hide_job)
            except tk.TclError:
                pass
            self._drop_hide_job = None

    def _drop_enter(self) -> None:
        self._cancel_drop_hide()
        try:
            self.root.configure(cursor="plus")
        except tk.TclError:
            pass
        if not self.busy:
            try:
                self.status_var.set("松开鼠标导入拖入的文件 / 目录")
            except Exception:  # noqa: BLE001
                pass

    def _leave_drop_hover(self) -> None:
        self._drop_hide_job = None
        try:
            self.root.configure(cursor="")
        except tk.TclError:
            pass
        try:
            if not self.busy and self.status_var.get() == "松开鼠标导入拖入的文件 / 目录":
                self.status_var.set("就绪")
        except Exception:  # noqa: BLE001
            pass

    def _drop_leave(self) -> None:
        self._cancel_drop_hide()
        try:
            self._drop_hide_job = self.root.after(120, self._leave_drop_hover)
        except tk.TclError:
            self._leave_drop_hover()

    def _on_drop_paths(self, paths: list[str]) -> bool:
        """按当前页签分发拖入的本地文件/目录路径。"""
        self._cancel_drop_hide()
        self._leave_drop_hover()
        if not paths:
            return False
        try:
            has_directory = any(Path(p).is_dir() for p in paths)
            image_paths = [p for p in paths if is_image_path(p)]
            # 批量处理页统一接收文件与目录；其他页拖入目录时自动切到批量处理并递归导入。
            if self.current_key == "batch" or has_directory:
                if self.current_key != "batch" and "batch" in self.tab_instances:
                    self._select_tab("batch")
                    if has_directory:
                        self.show_toast("已切换到批量处理并导入拖入内容", kind="info")
                batch_tab = self.tab_widgets.get("batch")
                handler = getattr(batch_tab, "on_drop_paths", None)
                if callable(handler):
                    return bool(handler(paths))
                return False
            tab = self.tab_widgets.get(self.current_key or "")
            handler = getattr(tab, "on_drop_paths", None)
            if callable(handler):
                handled = bool(handler(paths))
                if handled:
                    return True
            if image_paths:
                self.show_toast("当前页面不支持拖入图片，请切换到生成 / 提取 / 批量处理页", kind="warning")
            else:
                self.show_toast("未识别到可导入的图片文件", kind="warning")
        except Exception as exc:  # noqa: BLE001
            self.log(f"处理拖入文件失败：{exc}")
            self.show_toast(f"处理拖入文件失败：{exc}", kind="error")
        return False

    # ------------------------------------------------------------------ 导航
    def _make_group_label(self, parent, text: str, before=None) -> tk.Label:
        label = tk.Label(parent, text=text, font=(self.theme.ui_font, 10, "bold"), anchor="w", padx=12, pady=2)
        self.theme.register(label, "sidebar_muted")
        kwargs = {"fill": "x", "pady": (10, 2)}
        if before is not None:
            kwargs["before"] = before
        label.pack(**kwargs)
        return label

    def _create_nav_button(self, parent, label: str, key: str, before=None) -> tk.Button:
        btn = tk.Label(parent, text=label, anchor="w", padx=18, pady=6,
                       cursor="hand2", font=(self.theme.ui_font, 12))
        self.theme.register(btn, "sidebar_text")
        pack_kwargs = {"fill": "x", "pady": 0}
        if before is not None:
            pack_kwargs["before"] = before
        btn.pack(**pack_kwargs)
        btn.bind("<Button-1>", lambda _e, k=key: self._select_tab(k))
        btn.bind("<Enter>", lambda _e, k=key: self._on_nav_hover(k, True))
        btn.bind("<Leave>", lambda _e, k=key: self._on_nav_hover(k, False))
        self.nav_buttons[key] = btn
        return btn

    def _on_nav_hover(self, key: str, entering: bool) -> None:
        self._hovered_nav = key if entering else (None if self._hovered_nav == key else self._hovered_nav)
        self._restyle_nav_buttons()

    def _build_builtin_tabs(self) -> None:
        self._nav_group = None
        for key, label, cls, desc in BUILTIN_TABS:
            frame = ttk.Frame(self.content)
            try:
                tab = cls(frame, self)
                tab.pack(fill="both", expand=True)
                self.tab_instances[key] = frame
                self.tab_widgets[key] = tab
                self.tab_titles[key] = getattr(tab, "title", label) or label
                self.tab_descriptions[key] = desc
            except Exception as exc:  # noqa: BLE001
                frame.destroy()
                self.log(f"页签 {label} 创建失败：{exc}\n{traceback.format_exc()}")
                continue
            group = TAB_GROUPS.get(key, "功能")
            if group != self._nav_group:
                self._nav_group = group
                self._make_group_label(self.nav_frame, group, before=self.plugin_nav_holder)
            self._create_nav_button(self.nav_frame, label, key, before=self.plugin_nav_holder)

    def _restyle_nav_buttons(self) -> None:
        pal = self.theme.palette
        for key, btn in self.nav_buttons.items():
            try:
                active = key == self.current_key
                hovered = key == self._hovered_nav and not active
                bg = pal["sidebar_active"] if active else (pal["sidebar_hover"] if hovered else pal["sidebar"])
                btn.configure(bg=bg,
                              fg="#ffffff" if active else pal["sidebar_text"],
                              font=(self.theme.ui_font, 12, "bold" if active else "normal"))
            except tk.TclError:
                pass

    def _select_tab(self, key: str) -> None:
        if key not in self.tab_instances:
            return
        if self.current_frame is not None and self.current_key != key:
            try:
                self.current_frame.pack_forget()
            except tk.TclError:
                pass
        self.current_key = key
        self.current_frame = self.tab_instances[key]
        self.current_frame.pack(fill="both", expand=True)
        self.header_title.configure(text=self.tab_titles.get(key, key))
        desc = self.tab_descriptions.get(key, "")
        self.header_desc.configure(text=middle_ellipsis(desc, 58) if desc else "")
        self.config.set("last_tab", key)
        self.config.save()
        self._restyle_nav_buttons()

    def refresh_plugins_ui(self) -> None:
        """插件注册页签变化后，重建侧边栏“插件页签”与对应内容页。"""
        if self._refreshing_plugins:
            return
        self._refreshing_plugins = True
        try:
            if self.current_key and self.current_key.startswith("plugin:") and "plugins" in self.tab_instances:
                self._select_tab("plugins")
            for key in list(self.tab_instances.keys()):
                if not key.startswith("plugin:"):
                    continue
                frame = self.tab_instances.pop(key)
                self.tab_widgets.pop(key, None)
                self.nav_buttons.pop(key, None)
                self.tab_titles.pop(key, None)
                self.tab_descriptions.pop(key, None)
                if frame is self.current_frame:
                    self.current_frame = None
                try:
                    frame.destroy()
                except tk.TclError:
                    pass
            self.plugin_tab_frames.clear()
            for child in self.plugin_nav_holder.winfo_children():
                child.destroy()

            tabs = list(self.plugins.tabs)
            if tabs:
                label = self._make_group_label(self.plugin_nav_holder, "插件页签")
                label.configure(font=(self.theme.ui_font, 9))
            for idx, tab_info in enumerate(tabs):
                key = f"plugin:{idx}:{tab_info.title}"
                frame = ttk.Frame(self.content)
                title = tab_info.title
                try:
                    api = PluginAPI(self.plugins, tab_info.plugin_name)
                    widget = tab_info.factory(frame, api)
                    if widget is not None and widget.winfo_exists():
                        widget.pack(fill="both", expand=True)
                    self.tab_instances[key] = frame
                    self.tab_widgets[key] = widget if widget is not None and widget.winfo_exists() else frame
                    self.tab_titles[key] = title
                    self.tab_descriptions[key] = ("插件页签 · " + tab_info.plugin_name +
                                                  (f" · {tab_info.description}" if tab_info.description else ""))
                    self.plugin_tab_frames.append(frame)
                    self._create_nav_button(self.plugin_nav_holder, title, key)
                except Exception as exc:  # noqa: BLE001
                    try:
                        frame.destroy()
                    except tk.TclError:
                        pass
                    self.log(f"插件页签“{title}”创建失败：{exc}\n{traceback.format_exc()}")
            if getattr(self, "_drag_drop_enabled", False):
                for frame in self.plugin_tab_frames:
                    enable_file_drop_tree(
                        frame, self._on_drop_paths,
                        on_enter=self._drop_enter, on_leave=self._drop_leave,
                        recursive=True,
                    )
            plugins_tab = self.tab_widgets.get("plugins")
            if plugins_tab is not None and hasattr(plugins_tab, "refresh"):
                try:
                    plugins_tab.refresh()
                except Exception as exc:  # noqa: BLE001
                    self.log(f"刷新插件中心表格失败：{exc}")
            if self._plugin_summary_var is not None:
                failed = sum(1 for rec in self.plugins.records if rec.error is not None)
                summary = f"插件：{len(self.plugins.records)} 个 · 工具 {len(self.plugins.tools)} 个"
                if failed:
                    summary += f" · 失败 {failed}"
                self._plugin_summary_var.set(summary)
        finally:
            self._refreshing_plugins = False
        self._restyle_nav_buttons()

    def refresh_theme(self) -> None:
        name = self.theme.name
        try:
            self.theme_btn.configure(text="切换到浅色主题" if name == "dark" else "切换到深色主题")
        except tk.TclError:
            pass
        self._restyle_nav_buttons()
        for widget in list(self.tab_widgets.values()):
            handler = getattr(widget, "on_theme_changed", None)
            if callable(handler):
                try:
                    handler()
                except Exception:  # noqa: BLE001
                    pass
        if self._toast_label is not None:
            try:
                if self._toast_label.winfo_exists():
                    self._style_toast(self._toast_kind)
            except tk.TclError:
                pass

    def toggle_theme(self) -> None:
        name = self.theme.toggle()
        self.config.set("theme", name)
        self.config.save()
        self.refresh_theme()

    # ------------------------------------------------------------------ 提示 / 状态
    def show_toast(self, message: str, kind: str = "info", duration: int = 2600) -> None:
        """右上角非阻塞提示，自动消失。"""
        try:
            if self._toast_after is not None:
                self.root.after_cancel(self._toast_after)
                self._toast_after = None
            if self._toast_label is None or not self._toast_label.winfo_exists():
                self._toast_label = tk.Label(self.main, bd=0, padx=16, pady=10,
                                             font=(self.theme.ui_font, 11, "bold"))
            self._toast_kind = kind
            self._style_toast(kind)
            self._toast_label.configure(text=str(message))
            self._toast_label.place(relx=1.0, y=62, x=-24, anchor="ne")
            self._toast_label.lift()
            self._toast_after = self.root.after(max(800, int(duration)), self._hide_toast)
        except tk.TclError:
            pass

    def _style_toast(self, kind: str) -> None:
        if self._toast_label is None:
            return
        pal = self.theme.palette
        bg = pal["accent"]
        if kind == "success":
            bg = pal["success"]
        elif kind == "error":
            bg = pal["danger"]
        elif kind == "warning":
            bg = pal["warning"]
        self._toast_label.configure(bg=bg, fg="#ffffff")

    def _hide_toast(self) -> None:
        self._toast_after = None
        if self._toast_label is not None:
            try:
                self._toast_label.place_forget()
            except tk.TclError:
                pass

    def _update_task_badge(self, busy: bool, error: bool = False) -> None:
        if not hasattr(self, "task_badge"):
            return
        try:
            if error:
                self.task_badge.configure(text="● 有错误", style="StatusError.TLabel")
            elif busy:
                self.task_badge.configure(text="● 处理中", style="StatusBusy.TLabel")
            else:
                self.task_badge.configure(text="● 就绪", style="StatusIdle.TLabel")
        except tk.TclError:
            pass

    # ------------------------------------------------------------------ 状态 / 日志
    def set_current_image(self, path: str) -> None:
        if not path:
            self.current_image_path = None
            self.current_image_var.set("当前图片：（未选择）")
            return
        self.current_image_path = str(path)
        display = middle_ellipsis(self.current_image_path, 16)
        self.current_image_var.set(f"当前图片：{display}")
        for key, widget in list(self.tab_widgets.items()):
            handler = getattr(widget, "on_current_image_changed", None)
            if callable(handler):
                try:
                    handler(self.current_image_path)
                except Exception as exc:  # noqa: BLE001
                    self.log(f"通知页签 {key} 更新当前图片失败：{exc}")
        self.emit("image_loaded", self.current_image_path)

    def log(self, message: str) -> None:
        widget = getattr(self, "log_text", None)
        if widget is None:
            return
        ts = datetime.now().strftime("%H:%M:%S")
        text = str(message)
        lines = text.splitlines() or [""]
        try:
            widget.configure(state="normal")
            for line in lines:
                widget.insert("end", f"[{ts}] {line}\n")
            line_count = int(widget.index("end-1c").split(".")[0])
            if line_count > 1800:
                widget.delete("1.0", f"{line_count - 1500}.0")
            widget.see("end")
            widget.configure(state="disabled")
        except tk.TclError:
            pass

    def _toggle_log(self) -> None:
        self._set_log_expanded(not getattr(self, "log_expanded", False))

    def _set_log_expanded(self, expanded: bool) -> None:
        self.log_expanded = bool(expanded)
        try:
            if self.log_expanded:
                self.log_wrap.pack(side="bottom", fill="x", pady=(4, 0))
                self.log_text_wrap.pack(fill="x", pady=(8, 2))
                self.log_toggle_btn.configure(text="▾ 收起日志")
                self.log_clear_btn.pack(side="right", padx=(0, 6))
                self.log_copy_btn.pack(side="right", padx=(0, 6))
                self.log_text.see("end")
            else:
                self.log_text_wrap.pack_forget()
                self.log_wrap.pack_forget()
                self.log_clear_btn.pack_forget()
                self.log_copy_btn.pack_forget()
                self.log_toggle_btn.configure(text="▸ 运行日志")
        except tk.TclError:
            pass

    def _copy_log(self) -> None:
        try:
            text = self.log_text.get("1.0", "end-1c")
        except tk.TclError:
            return
        copy_to_clipboard(self.root, text)
        self.show_toast("运行日志已复制", kind="success")
        self.log("运行日志已复制到剪贴板")

    def _clear_log(self) -> None:
        try:
            self.log_text.configure(state="normal")
            self.log_text.delete("1.0", "end")
            self.log_text.configure(state="disabled")
        except tk.TclError:
            pass

    def emit(self, event: str, *args) -> None:
        try:
            self.plugins.emit(event, *args)
        except Exception as exc:  # noqa: BLE001
            self.log(f"触发插件钩子 {event} 失败：{exc}")

    # ------------------------------------------------------------------ 快捷键
    def _on_primary_shortcut(self, _event=None):
        try:
            key = self.current_key
            widget = self.tab_widgets.get(key) if key else None
            handler = getattr(widget, "run_primary", None)
            if callable(handler) and handler():
                return "break"
        except Exception as exc:  # noqa: BLE001
            self.log(f"快捷键执行失败：{exc}")
        return None

    def _on_focus_path_shortcut(self, _event=None):
        try:
            key = self.current_key
            widget = self.tab_widgets.get(key) if key else None
            handler = getattr(widget, "focus_primary_path", None)
            if callable(handler) and handler():
                return "break"
        except Exception as exc:  # noqa: BLE001
            self.log(f"聚焦路径输入框失败：{exc}")
        return None

    # ------------------------------------------------------------------ 配置保存
    def _on_root_configure(self, event) -> None:
        if event.widget is not self.root:
            return
        if self._geometry_job is not None:
            try:
                self.root.after_cancel(self._geometry_job)
            except tk.TclError:
                pass
        try:
            self._geometry_job = self.root.after(500, self._remember_geometry)
        except tk.TclError:
            self._geometry_job = None

    def _remember_geometry(self) -> None:
        self._geometry_job = None
        try:
            if self.root.state() == "normal":
                self.config.set("geometry", self.root.geometry())
        except tk.TclError:
            pass

    def save_config(self) -> None:
        self._remember_geometry()
        self.config.save()

    # ------------------------------------------------------------------ 后台任务与队列
    def post(self, callback: Callable[[], None]) -> None:
        self._queue.put(("callback", callback))

    def post_log(self, message: str) -> None:
        self._queue.put(("log", message))

    def post_progress(self, fraction: float, text: str = "") -> None:
        self._queue.put(("progress", float(fraction), text))

    def run_task(self, title: str, func: Callable[[], Any],
                 on_success: Optional[Callable[[Any], None]] = None,
                 on_error: Optional[Callable[[Exception, str], None]] = None,
                 cancelable: bool = False) -> bool:
        if self.busy:
            self.show_toast("已有任务正在运行，请等待完成或取消", kind="warning")
            return False
        self.busy = True
        self.cancel_event.clear()
        self._task_serial += 1
        serial = self._task_serial
        try:
            self.status_var.set(f"正在执行：{title}")
            self.progress.configure(mode="indeterminate", maximum=100, value=0)
            self.progress.start(12)
            self.cancel_btn.configure(state="normal" if cancelable else "disabled")
            self._update_task_badge(True)
        except tk.TclError:
            pass
        self.log(f"开始任务：{title}")
        self.emit("task_started", title)

        def runner():
            try:
                result = func()
                self._queue.put(("success", title, result, on_success, serial))
            except Exception as exc:  # noqa: BLE001
                self._queue.put(("error", title, exc, traceback.format_exc(), on_error, serial))

        threading.Thread(target=runner, daemon=True, name=f"qcore-task-{serial}").start()
        return True

    def _finish_task(self) -> None:
        self.busy = False
        try:
            self.progress.stop()
            self.progress.configure(mode="determinate", value=0)
            self.status_var.set("就绪")
            self.cancel_btn.configure(state="disabled")
            self._update_task_badge(False)
        except tk.TclError:
            pass

    def cancel_current(self) -> None:
        if not self.busy:
            return
        self.cancel_event.set()
        try:
            self.status_var.set("正在取消任务，等待当前项完成…")
            self._update_task_badge(True)
        except tk.TclError:
            pass
        self.log("已请求取消当前任务")

    def _poll_queue(self) -> None:
        """处理后台任务队列；单条消息异常不得中断后续轮询与界面操作。"""
        if self._closing:
            return
        try:
            for _ in range(200):
                try:
                    item = self._queue.get_nowait()
                except queue.Empty:
                    break
                kind = item[0]
                try:
                    if kind == "callback":
                        _, callback = item
                        callback()
                    elif kind == "log":
                        self.log(item[1])
                    elif kind == "progress":
                        _, fraction, text = item
                        if str(self.progress.cget("mode")) != "determinate":
                            self.progress.stop()
                            self.progress.configure(mode="determinate", maximum=100)
                        self.progress["value"] = max(0.0, min(100.0, fraction * 100.0))
                        if text:
                            self.status_var.set(text)
                    elif kind == "success":
                        _, title, result, on_success, _serial = item
                        self._finish_task()
                        if on_success is not None:
                            try:
                                on_success(result)
                            except Exception as exc:  # noqa: BLE001
                                self.log(f"任务“{title}”结果处理失败：{exc}\n{traceback.format_exc()}")
                        self.log(f"任务完成：{title}")
                        try:
                            self.emit("task_finished", title, result)
                        except Exception as exc:  # noqa: BLE001
                            self.log(f"任务“{title}”完成事件分发失败：{exc}")
                    elif kind == "error":
                        _, title, exc, tb_text, on_error, _serial = item
                        self._finish_task()
                        try:
                            self._update_task_badge(False, error=True)
                        except Exception:  # noqa: BLE001
                            pass
                        if on_error is not None:
                            try:
                                on_error(exc, tb_text)
                            except Exception as callback_exc:  # noqa: BLE001
                                self.log(f"任务“{title}”错误回调失败：{callback_exc}\n{tb_text}")
                        else:
                            self.log(f"任务失败：{title}：{exc}\n{tb_text}")
                        try:
                            self.emit("task_finished", title, {"error": str(exc)})
                        except Exception as emit_exc:  # noqa: BLE001
                            self.log(f"任务“{title}”完成事件分发失败：{emit_exc}")
                except tk.TclError:
                    # 控件可能正在销毁或临时不可用；跳过该消息，保持队列继续运行。
                    continue
                except Exception as exc:  # noqa: BLE001
                    try:
                        self.log(f"后台消息处理失败：{exc}\n{traceback.format_exc()}")
                    except Exception:  # noqa: BLE001
                        pass
        finally:
            if not self._closing:
                try:
                    self.root.after(80, self._poll_queue)
                except tk.TclError:
                    pass

    def _on_close(self) -> None:
        self._cancel_drop_hide()
        if self.busy:
            if not messagebox.askyesno("退出确认", "仍有任务正在运行，确定退出吗？", parent=self.root):
                return
            self.cancel_event.set()
        for widget in list(self.tab_widgets.values()):
            handler = getattr(widget, "on_close", None)
            if callable(handler):
                try:
                    handler()
                except Exception:  # noqa: BLE001
                    pass
        try:
            self.save_config()
        except Exception:  # noqa: BLE001
            pass
        self._closing = True
        try:
            self.root.destroy()
        except tk.TclError:
            pass


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="qcore-watermark-gui",
        description="QcoreScanKit 图片水印跨平台图形界面（Tkinter）",
    )
    parser.add_argument("--theme", choices=["light", "dark"], default=None,
                        help="初始主题（默认读取上次保存的主题）")
    parser.add_argument("--plugin-dir", action="append", default=None,
                        help="额外插件目录，可重复指定；默认加载 ~/.qcore_watermark/plugins")
    parser.add_argument("--tab", choices=[spec[0] for spec in BUILTIN_TABS],
                        default=None, help="启动后打开的功能页")
    parser.add_argument("--version", action="store_true", help="打印版本并退出")
    args = parser.parse_args(argv)

    if args.version:
        from .. import __version__
        print(f"qcore-watermark-gui {__version__}")
        return 0

    try:
        root = tk.Tk()
    except tk.TclError as exc:
        print(f"无法启动图形界面（缺少显示环境或 Tkinter 不可用）：{exc}", file=sys.stderr)
        return 2

    try:
        app = WatermarkApp(root, theme_name=args.theme, plugin_dirs=args.plugin_dir,
                           initial_tab=args.tab)

        def report_exception(exc_type, exc_value, exc_tb):
            text = "".join(traceback.format_exception(exc_type, exc_value, exc_tb))
            try:
                app.log(f"未捕获异常：{text}")
            except Exception:  # noqa: BLE001
                pass
            try:
                messagebox.showerror("程序异常", f"{exc_type.__name__}: {exc_value}", parent=root)
            except Exception:  # noqa: BLE001
                pass

        root.report_callback_exception = report_exception
    except Exception as exc:  # noqa: BLE001
        print(f"图形界面初始化失败：{exc}\n{traceback.format_exc()}", file=sys.stderr)
        try:
            root.destroy()
        except tk.TclError:
            pass
        return 1

    root.mainloop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
