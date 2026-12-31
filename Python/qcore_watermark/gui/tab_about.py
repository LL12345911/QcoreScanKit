"""设置与关于页签（PySide6）：界面设置、版本更新、环境自检与功能说明。"""

from __future__ import annotations

import platform
import sys
from pathlib import Path
from typing import Any, Optional

import PIL
import numpy
import PySide6
from PySide6.QtCore import Qt, QTimer, qVersion
from PySide6.QtWidgets import (
    QCheckBox, QFileDialog, QFrame, QGridLayout, QHBoxLayout, QLabel, QMessageBox, QSpinBox, QVBoxLayout, QWidget,
)

from .. import __version__
from ..changelog import VERSION_HISTORY, format_release_notes
from ..update_check import (
    RELEASES_URL, ReleaseInfo, UpdateCheckResult, check_for_updates, fetch_releases, parse_version,
)
from .common import (
    BaseTab, Card, PathPicker, make_button, make_label, make_scroll_body, make_text_edit,
    open_path_external,
)
from .config import DEFAULT_MIN_WINDOW_HEIGHT, DEFAULT_MIN_WINDOW_WIDTH
from .plugins import EXAMPLE_PLUGIN_SOURCE

ABOUT_TEXT = """Qcore 工具集（跨平台 Python 版 · PySide6 界面）

功能概览：
• 生成水印：默认载体 / 已有图片载体，标准 DCT / 抗攻击盲水印 / 自动选择，强度、仅亮度，实时容量显示，一键复制 Python 代码与 CLI 命令。
• 提取水印：自动（DCT → 盲水印/扩展）、仅固定帧盲水印、仅标准 DCT（含四方向旋转回退），盲水印高级参数（d1/d2/密码/快速模式/仅亮度/自适应强度），结果可复制、保存 JSON。
• 盲水印 / 自由水印：固定帧盲水印生成与提取；自由水印支持原始字符串、0/1 比特流、整张灰度水印图片的嵌入与提取。
• 攻击模拟：crop、crop_pixels、resize、bright、shelter、salt_pepper、rotate、cut_height、cut_width、cut_screenshot、pad_to_size、tile_to_size，可攻击后自动提取验证。
• 几何恢复：无原图裁剪自动恢复（普通 / 旋转感知 / 超时控制）、无原图缩放+旋转联合搜索（固定帧，支持缩放/带填充角小角度旋转/90°+缩放）、旋转自动恢复、透视自动恢复、原图+模板裁剪匹配、手动旋转/透视恢复。
• 批量处理：统一目录/图片选择器（同时多选目录与图片、自动递归子目录、跳过隐藏目录）、列表排序与空状态、按“所选目录名/子目录”保留输出结构、覆盖/跳过/冲突重命名、进度与取消、只看失败/跳过、只看成功、失败重试、结果图片单张另存与全部图片按目录结构保存到本地、结果导出 JSON/CSV（含相对路径与耗时）。
• 接口批量提取：接口分页自动遍历与 URL 文本两种来源，字段路径解析、多 URL 分隔符拆分、并发下载、结果预览与复制、下载原图另存与批量保存到本地、导出 JSON/CSV。
• 容量与 JSON：按像素尺寸实时容量查询、常用尺寸预设、载荷占用检查与一键带入生成页、上传元数据（traceId/uploadTime 按本地时区）构造、紧凑 JSON 与按容量逐项裁剪。
• 插件中心：扫描插件目录、添加任意 .py 插件、安装示例插件、重新加载、执行插件工具、插件加载失败详情查看；支持注册自定义工具、页签与事件钩子。
• 脚本控制台：内置核心模块命名空间、保留变量、捕获输出、运行历史与恢复、示例片段，可执行任意 Python 脚本。
• 界面体验：明/暗主题、统一字体与配色、可滚动页面、右上角非阻塞提示、内联参数校验、快捷键 Cmd/Ctrl+Enter 执行当前主操作、Cmd/Ctrl+L 聚焦路径输入框、支持拖拽文件与目录、配置持久化（主题/窗口/最近目录/参数）；大图查看器支持实时同步批量处理新增结果、停留在末尾自动跟随最新图片、点击按钮或按 S 保存当前大图到本地；支持放大/缩小查看（按钮、滚轮、+/- 快捷键、0 适应窗口、1 原尺寸，放大后可滚动浏览）。
• 识别结果详情：接口批量提取页加高水印文本区域，可显示更多水印内容，同时保持结果明细与提示布局稳定不抖动。

跨端一致性：
Python 实现与 iOS QcoreScanKit 算法保持对齐，包含确定性载体渲染、DCT 标准水印、盲水印固定帧/核心重复帧/扩展自由水印、紧凑 JSON 裁剪与几何恢复等能力。

插件开发：
在 ~/.qcore_watermark/plugins/ 放置 .py 文件并定义 register(api)，即可注册工具/页签/钩子。
也可通过环境变量 QCORE_WATERMARK_PLUGIN_DIR、插件中心“插件环境”（自定义插件目录与环境变量，持久化保存）或界面“添加插件文件…”扩展。
"""

EXAMPLE_SHOW = "示例插件源码（安装后可修改并重新加载）：\n\n" + EXAMPLE_PLUGIN_SOURCE


class SettingsTab(BaseTab):
    title = "设置"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._loading_settings = False
        self._latest_release_url = RELEASES_URL
        self._update_checking = False
        self._build_ui()
        self._update_theme_label()
        if self.config is not None and bool(self.config.section("update").get("auto_check", False)):
            QTimer.singleShot(1200, self._check_updates)

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.addWidget(make_label("设置", "title"))
        body.addWidget(make_label("界面主题、窗口尺寸、默认输出目录、更新与维护", "subtitle"))

        # 版本与更新
        update_card = Card("版本与更新")
        update_row = QHBoxLayout()
        update_row.setSpacing(8)
        update_row.addWidget(make_label(f"当前版本：v{__version__}", "muted"))
        self.update_status_label = make_label("尚未检查", "muted")
        update_row.addWidget(self.update_status_label)
        update_row.addStretch(1)
        self.check_update_btn = make_button("检查更新", "primary", self._check_updates)
        self.open_release_btn = make_button("打开发布页", "secondary", self._open_release_page)
        update_row.addWidget(self.check_update_btn)
        update_row.addWidget(self.open_release_btn)
        update_card.body.addLayout(update_row)
        auto_row = QHBoxLayout()
        auto_row.setSpacing(8)
        self.auto_update_cb = QCheckBox("启动时自动检查更新")
        self.auto_update_cb.setChecked(
            bool(self.config.section("update").get("auto_check", False)) if self.config is not None else False)
        self.auto_update_cb.toggled.connect(self._on_auto_update_toggled)
        auto_row.addWidget(self.auto_update_cb)
        auto_row.addWidget(make_label("通过 GitHub Releases 检查最新版本（需联网）", "hint"))
        auto_row.addStretch(1)
        update_card.body.addLayout(auto_row)
        self.update_text = make_text_edit(
            "点击“检查更新”查询 GitHub Releases 最新版本；检查结果与更新说明会显示在这里。", readonly=True)
        self.update_text.setFixedHeight(96)
        update_card.body.addWidget(self.update_text)
        body.addWidget(update_card)

        # 设置
        settings = Card("界面与默认设置")
        theme_row = QHBoxLayout()
        theme_row.addWidget(make_label("主题", "muted"))
        self.theme_label = make_label("", "success")
        theme_row.addWidget(self.theme_label)
        self.toggle_theme_btn = make_button("切换明暗主题", "secondary", self._toggle_theme)
        theme_row.addWidget(self.toggle_theme_btn)
        theme_row.addStretch(1)
        settings.body.addLayout(theme_row)

        # 窗口最小宽高：默认值更紧凑，可在设置中按屏幕大小调整并立即生效。
        size_row = QHBoxLayout()
        size_row.setSpacing(8)
        size_row.addWidget(make_label("窗口最小宽度", "muted"))
        min_w_limits, min_h_limits = self.app.window_min_limits()
        self.min_width_spin = QSpinBox()
        self.min_width_spin.setRange(*min_w_limits)
        self.min_width_spin.setSuffix(" px")
        self.min_width_spin.setValue(int(getattr(self.app, "_min_window_width", DEFAULT_MIN_WINDOW_WIDTH)))
        size_row.addWidget(self.min_width_spin)
        size_row.addSpacing(12)
        size_row.addWidget(make_label("窗口最小高度", "muted"))
        self.min_height_spin = QSpinBox()
        self.min_height_spin.setRange(*min_h_limits)
        self.min_height_spin.setSuffix(" px")
        self.min_height_spin.setValue(int(getattr(self.app, "_min_window_height", DEFAULT_MIN_WINDOW_HEIGHT)))
        size_row.addWidget(self.min_height_spin)
        size_row.addStretch(1)
        settings.body.addLayout(size_row)

        # 窗口最大宽高：默认跟随屏幕可用最大宽高，也可手动设置（不超过屏幕）。
        max_row = QHBoxLayout()
        max_row.setSpacing(8)
        max_row.addWidget(make_label("窗口最大宽度", "muted"))
        self.max_width_spin = QSpinBox()
        self.max_width_spin.setSuffix(" px")
        max_row.addWidget(self.max_width_spin)
        max_row.addSpacing(12)
        max_row.addWidget(make_label("窗口最大高度", "muted"))
        self.max_height_spin = QSpinBox()
        self.max_height_spin.setSuffix(" px")
        max_row.addWidget(self.max_height_spin)
        max_row.addStretch(1)
        settings.body.addLayout(max_row)
        self.min_size_hint = make_label("", "hint")
        self.min_size_hint.setWordWrap(True)
        settings.body.addWidget(self.min_size_hint)

        config_path = self.config.path if self.config is not None else Path.home() / ".qcore_watermark" / "gui_config.json"
        cfg_label = make_label(f"配置文件：{config_path}", "muted")
        cfg_label.setWordWrap(True)
        cfg_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        settings.body.addWidget(cfg_label)

        self._loading_settings = True
        self._sync_max_window_controls()
        self.min_width_spin.valueChanged.connect(self._on_min_window_size_changed)
        self.min_height_spin.valueChanged.connect(self._on_min_window_size_changed)
        self.max_width_spin.valueChanged.connect(self._on_max_window_size_changed)
        self.max_height_spin.valueChanged.connect(self._on_max_window_size_changed)
        self._update_min_size_hint()
        self.default_out_picker = PathPicker(settings, "默认输出目录", "dir", on_change=self._on_default_out_changed)
        default_out = str(self.config.get("default_output_dir", "") or "") if self.config is not None else ""
        if default_out:
            self.default_out_picker.set(default_out)
        settings.body.addWidget(self.default_out_picker)

        btns = QHBoxLayout()
        btns.setSpacing(8)
        self.self_check_btn = make_button("环境自检", "primary", self._run_self_check)
        self.clear_recent_btn = make_button("清除最近目录", "secondary", self._clear_recent)
        self.reset_settings_btn = make_button("将所有自定义设置恢复为默认值", "secondary", self._reset_settings)
        self.open_config_dir_btn = make_button("打开配置目录", "secondary", self._open_config_dir)
        for b in (self.self_check_btn, self.clear_recent_btn, self.reset_settings_btn, self.open_config_dir_btn):
            btns.addWidget(b)
        btns.addStretch(1)
        settings.body.addLayout(btns)
        note = make_label("说明：主题、窗口尺寸、最近目录、生成/提取/批量/攻击页参数会自动保存；修改默认输出目录后，新建任务优先使用该目录。", "hint")
        note.setWordWrap(True)
        settings.body.addWidget(note)
        self.check_text = make_text_edit("点击“环境自检”检查 PySide6、Pillow、NumPy 与水印核心模块是否可用。", readonly=True)
        self.check_text.setFixedHeight(130)
        settings.body.addWidget(self.check_text)
        self._loading_settings = False
        body.addWidget(settings)

        # 导航栏条目显示/隐藏
        nav_card = Card("导航栏条目")
        nav_hint = make_label("勾选需要在左侧导航栏显示的条目；取消勾选后条目会自动隐藏，整组都隐藏时分类标题一并隐藏。", "hint")
        nav_hint.setWordWrap(True)
        nav_card.body.addWidget(nav_hint)
        self.nav_items_container = QWidget()
        self.nav_items_grid = QGridLayout(self.nav_items_container)
        self.nav_items_grid.setContentsMargins(0, 0, 0, 0)
        self.nav_items_grid.setHorizontalSpacing(18)
        self.nav_items_grid.setVerticalSpacing(6)
        self.nav_item_checkboxes: dict[str, QCheckBox] = {}
        nav_card.body.addWidget(self.nav_items_container)
        body.addWidget(nav_card)
        body.addStretch(1)

    # ------------------------------------------------------------------ 设置
    def on_theme_changed(self) -> None:
        self._update_theme_label()

    def _update_theme_label(self) -> None:
        if hasattr(self, "theme_label"):
            self.theme_label.setText("深色" if self.app.theme.name == "dark" else "浅色")

    def _toggle_theme(self) -> None:
        self.app.toggle_theme()
        self._update_theme_label()
        self.toast("已切换主题", "success")

    def _sync_max_window_controls(self) -> None:
        """按当前最小宽高和屏幕上限刷新最大宽高输入框的范围与取值。"""
        if not hasattr(self, "max_width_spin"):
            return
        min_w = self.min_width_spin.value()
        min_h = self.min_height_spin.value()
        upper_w, upper_h = self.app.window_max_limits(min_w, min_h)
        self.max_width_spin.setRange(min_w, upper_w)
        self.max_height_spin.setRange(min_h, upper_h)
        self.max_width_spin.setValue(int(getattr(self.app, "_max_window_width", upper_w)))
        self.max_height_spin.setValue(int(getattr(self.app, "_max_window_height", upper_h)))

    def _update_min_size_hint(self) -> None:
        if hasattr(self, "min_size_hint"):
            self.min_size_hint.setText(
                f"最小默认 {DEFAULT_MIN_WINDOW_WIDTH} × {DEFAULT_MIN_WINDOW_HEIGHT} px；"
                "最大默认跟随屏幕可用最大宽高。修改后立即生效并自动保存。"
            )

    def _on_min_window_size_changed(self, *_args: Any) -> None:
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        if not hasattr(self, "min_width_spin") or not hasattr(self, "min_height_spin"):
            return
        width = self.min_width_spin.value()
        height = self.min_height_spin.value()
        self.app.apply_window_min_size(width, height, save=True)
        self._loading_settings = True
        try:
            self._sync_max_window_controls()
        finally:
            self._loading_settings = False

    def _on_max_window_size_changed(self, *_args: Any) -> None:
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        if not hasattr(self, "max_width_spin") or not hasattr(self, "max_height_spin"):
            return
        width = self.max_width_spin.value()
        height = self.max_height_spin.value()
        self.app.apply_window_max_size(width, height, save=True)

    def _on_default_out_changed(self, value: str) -> None:
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        self.config.set("default_output_dir", value.strip())
        self.config.save()

    def _on_auto_update_toggled(self, checked: bool) -> None:
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        self.config.update_section("update", auto_check=bool(checked))
        self.config.save()

    # ------------------------------------------------------------------ 导航栏条目显隐
    def refresh_nav_visibility_items(self) -> None:
        """按当前导航条目重建显示/隐藏复选框。"""
        if not hasattr(self, "nav_items_grid"):
            return
        while self.nav_items_grid.count():
            item = self.nav_items_grid.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
        self.nav_item_checkboxes = {}
        keys = list(getattr(self.app, "nav_buttons", {}).keys())
        if not keys:
            keys = list(getattr(self.app, "tab_instances", {}).keys())
        if not keys:
            return
        is_visible = getattr(self.app, "is_nav_item_visible", None)
        cols = 2 if len(keys) > 8 else 1
        self._loading_settings = True
        try:
            for index, key in enumerate(keys):
                title = getattr(self.app, "tab_titles", {}).get(key, key)
                checkbox = QCheckBox(title)
                desc = getattr(self.app, "tab_descriptions", {}).get(key, "")
                if desc:
                    checkbox.setToolTip(desc)
                checkbox.setChecked(bool(is_visible(key)) if callable(is_visible) else True)
                checkbox.toggled.connect(
                    lambda checked, k=key: self._on_nav_item_toggled(k, checked))
                self.nav_items_grid.addWidget(checkbox, index // cols, index % cols)
                self.nav_item_checkboxes[key] = checkbox
        finally:
            self._loading_settings = False

    def _on_nav_item_toggled(self, key: str, checked: bool) -> None:
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        setter = getattr(self.app, "set_nav_item_visible", None)
        if callable(setter):
            setter(key, bool(checked), save=True)

    def _check_updates(self) -> None:
        if self._update_checking:
            return
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        self._update_checking = True
        self.update_status_label.setText("正在检查…")
        self.update_status_label.setObjectName("muted")
        self.update_text.setPlainText("正在连接 GitHub Releases 检查最新版本…")
        self.check_update_btn.setEnabled(False)

        def worker() -> UpdateCheckResult:
            return check_for_updates(__version__)

        started = self.run_task("检查更新", worker, on_success=self._on_update_result,
                                on_error=self._on_update_error, cancelable=False)
        if not started:
            self._update_checking = False
            self.check_update_btn.setEnabled(True)
            self.update_status_label.setText("检查失败")
            self.update_text.setPlainText("无法启动检查更新任务（可能已有任务在运行）")

    def _on_update_result(self, result: UpdateCheckResult) -> None:
        self._update_checking = False
        self.check_update_btn.setEnabled(True)
        self._latest_release_url = result.release_url or RELEASES_URL
        if result.error:
            self.update_status_label.setText("检查失败")
            self.update_status_label.setObjectName("error")
            self.update_text.setPlainText(
                f"{result.error}\n\n可点击“打开发布页”手动查看：{RELEASES_URL}")
            self.toast(result.error, "warning")
            return
        if result.has_update:
            self.update_status_label.setText(f"发现新版本 v{result.latest_version}")
            self.update_status_label.setObjectName("success")
            lines = [
                f"当前版本：v{result.current_version}",
                f"最新版本：v{result.latest_version}（{result.release_name}）",
                f"下载/发布页：{self._latest_release_url}",
            ]
            if result.notes:
                lines.extend(["", "更新说明：", result.notes])
            self.update_text.setPlainText("\n".join(lines))
            self.toast(f"发现新版本 v{result.latest_version}，可点击“打开发布页”查看", "success")
            self.log(f"发现新版本：v{result.latest_version}（当前 v{result.current_version}）")
        else:
            self.update_status_label.setText("已是最新版本")
            self.update_status_label.setObjectName("success")
            self.update_text.setPlainText(
                f"当前已是最新版本：v{result.current_version}（最新发布：v{result.latest_version}）\n"
                f"发布页：{self._latest_release_url}")
            self.toast("当前已是最新版本", "success")
            self.log(f"检查更新完成：当前 v{result.current_version} 已是最新版本")
        self._refresh_status_style(self.update_status_label)

    def _on_update_error(self, exc: Exception, tb: str) -> None:
        self._update_checking = False
        self.check_update_btn.setEnabled(True)
        self.update_status_label.setText("检查失败")
        self.update_status_label.setObjectName("error")
        self.update_text.setPlainText(f"检查更新失败：{exc}\n\n可点击“打开发布页”手动查看：{RELEASES_URL}")
        self._refresh_status_style(self.update_status_label)
        self.toast(f"检查更新失败：{exc}", "error")
        self.log(f"检查更新失败：{exc}\n{tb}")

    def _refresh_status_style(self, label: QLabel) -> None:
        style = label.style()
        if style is not None:
            style.unpolish(label)
            style.polish(label)
        label.update()

    def _open_release_page(self) -> None:
        import webbrowser
        url = self._latest_release_url or RELEASES_URL
        try:
            webbrowser.open(url)
        except Exception:  # noqa: BLE001
            pass
        self.log(f"打开版本发布页：{url}")

    def _clear_recent(self) -> None:
        if self.config is None:
            return
        self.config.clear_recent_dirs()
        self.config.save()
        self.toast("已清除最近目录记录", "success")
        self.log("已清除最近目录记录")

    def _reset_settings(self) -> None:
        if self.config is None:
            return
        reply = QMessageBox.question(
            self, "恢复所有默认设置",
            "将把所有自定义设置恢复为默认值：主题、侧边栏宽度与收起状态、导航分类折叠状态、"
            "导航栏条目显示/隐藏状态、窗口尺寸、默认输出目录、最近目录、插件自定义目录与环境变量、"
            "自动检查更新以及各页签参数。\n是否继续？",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No,
        )
        if reply != QMessageBox.StandardButton.Yes:
            return
        self.config.reset()
        self.config.set("last_tab", "settings")
        self.config.save()
        try:
            self.app.theme.name = "dark" if self.config.get("theme", "light") == "dark" else "light"
            self.app.theme.apply()
            if hasattr(self.app, "_update_theme_button"):
                self.app._update_theme_button()
            for tab in getattr(self.app, "tab_instances", {}).values():
                handler = getattr(tab, "on_theme_changed", None)
                if callable(handler):
                    try:
                        handler()
                    except Exception:  # noqa: BLE001
                        pass
        except Exception:  # noqa: BLE001
            pass
        try:
            reset_layout = getattr(self.app, "reset_sidebar_layout", None)
            if callable(reset_layout):
                reset_layout(save=False)
        except Exception:  # noqa: BLE001
            pass
        try:
            plugins = getattr(self.app, "plugins", None)
            if plugins is not None and hasattr(plugins, "reset_configuration"):
                plugins.reset_configuration()
            if hasattr(self.app, "refresh_plugins_ui"):
                self.app.refresh_plugins_ui()
        except Exception:  # noqa: BLE001
            pass
        self._loading_settings = True
        try:
            self.default_out_picker.set("")
            self.auto_update_cb.setChecked(False)
            self.min_width_spin.setValue(DEFAULT_MIN_WINDOW_WIDTH)
            self.min_height_spin.setValue(DEFAULT_MIN_WINDOW_HEIGHT)
            self.app.apply_window_min_size(DEFAULT_MIN_WINDOW_WIDTH, DEFAULT_MIN_WINDOW_HEIGHT, save=False)
            self._sync_max_window_controls()
        finally:
            self._loading_settings = False
        # 各页签控件恢复默认，避免关闭时旧控件值写回配置。
        for tab in list(getattr(self.app, "tab_instances", {}).values()):
            handler = getattr(tab, "on_settings_reset", None)
            if callable(handler):
                try:
                    handler()
                except Exception as exc:  # noqa: BLE001
                    self.log(f"重置页签设置失败：{exc}")
        self._update_theme_label()
        self.toast("所有自定义设置已恢复为默认值", "success")
        self.log("所有自定义设置已恢复为默认值")

    def _open_config_dir(self) -> None:
        if self.config is None:
            return
        parent = self.config.path.parent
        try:
            parent.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
        open_path_external(parent)

    # ------------------------------------------------------------------ 环境自检
    def _run_self_check(self) -> None:
        results: list[str] = []

        def check(name: str, func):
            try:
                detail = func()
                results.append(f"[通过] {name}" + (f"：{detail}" if detail else ""))
            except Exception as exc:  # noqa: BLE001
                results.append(f"[失败] {name}：{exc}")

        check("PySide6 / Qt", lambda: f"{PySide6.__version__} / {qVersion()}")
        check("Pillow 图像库", lambda: PIL.__version__)
        check("NumPy 数值库", lambda: numpy.__version__)
        try:
            from .. import watermark as wm_check

            def watermark_check():
                img = wm_check.create_carrier_image("SelfCheck-2026", 360, 360)
                res = wm_check.extract(img)
                if res is None or res.text != "SelfCheck-2026":
                    raise RuntimeError("水印生成/提取回环失败")
                return f"生成→提取回环通过（{img.width}×{img.height}）"

            check("水印核心模块", watermark_check)
        except Exception as exc:  # noqa: BLE001
            results.append(f"[失败] 水印核心模块导入：{exc}")
        try:
            from .. import blind as blind_check

            def blind_check_fn():
                opts = blind_check.default_options()
                img = blind_check.create_carrier_image("SelfCheck", 600, 600, opts)
                res = blind_check.extract(img, opts)
                if res is None or res.text != "SelfCheck":
                    raise RuntimeError("固定帧盲水印回环失败")
                return "固定帧盲水印回环通过"

            check("盲水印模块", blind_check_fn)
        except Exception as exc:  # noqa: BLE001
            results.append(f"[失败] 盲水印模块导入：{exc}")
        config_dir = self.config.path.parent if self.config is not None else (Path.home() / ".qcore_watermark")
        for path in (self.app.plugins.default_dir, config_dir):
            try:
                path.mkdir(parents=True, exist_ok=True)
                probe = path / ".qcore_write_probe"
                probe.write_text("ok", encoding="utf-8")
                probe.unlink(missing_ok=True)
                results.append(f"[通过] 目录可写：{path}")
            except Exception as exc:  # noqa: BLE001
                results.append(f"[失败] 目录不可写：{path}：{exc}")
        results.append(f"主题：{self.app.theme.name}    插件：{len(self.app.plugins.records)} 个 / 工具 {len(self.app.plugins.tools)} 个")
        self.check_text.setPlainText("\n".join(results) + "\n")
        failed = any(line.startswith("[失败]") for line in results)
        self.toast("环境自检完成" + ("：存在失败项" if failed else "：全部通过"),
                   "warning" if failed else "success")
        self.log("环境自检结果：\n" + "\n".join(results))


class AboutTab(BaseTab):
    title = "关于"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._online_releases: list[ReleaseInfo] = []
        self._releases_syncing = False
        self.changelog_entries: list[dict[str, Any]] = []
        self._build_ui()
        self._render_changelog()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.addWidget(make_label("Qcore 工具集", "title"))
        body.addWidget(make_label(f"版本 {__version__}  ·  跨平台 Python / PySide6 图形界面", "subtitle"))

        # 每个版本的更新内容：按版本号从新到旧展示，当前版本增加徽标。
        changelog_card = Card("更新内容")
        self.changelog_card = changelog_card
        sync_row = QHBoxLayout()
        sync_row.setSpacing(8)
        self.changelog_status_label = make_label("当前显示内置版本记录，可同步 GitHub Releases 获取全部线上更新内容。", "muted")
        self.changelog_status_label.setWordWrap(True)
        sync_row.addWidget(self.changelog_status_label, 1)
        self.sync_releases_btn = make_button("同步 GitHub Releases", "primary", self._sync_releases)
        self.open_releases_page_btn = make_button("打开发布页", "secondary", self._open_releases_page)
        sync_row.addWidget(self.sync_releases_btn)
        sync_row.addWidget(self.open_releases_page_btn)
        changelog_card.body.addLayout(sync_row)

        self.changelog_container = QWidget()
        self.changelog_layout = QVBoxLayout(self.changelog_container)
        self.changelog_layout.setContentsMargins(0, 0, 0, 0)
        self.changelog_layout.setSpacing(10)
        changelog_card.body.addWidget(self.changelog_container)
        body.addWidget(changelog_card)

        about_card = Card("功能说明")
        about_text = make_text_edit("", readonly=True)
        about_text.setPlainText(ABOUT_TEXT)
        about_text.setMinimumHeight(260)
        about_card.body.addWidget(about_text)
        body.addWidget(about_card)

        env_card = Card("运行环境")
        config_path = self.config.path if self.config is not None else Path.home() / ".qcore_watermark" / "gui_config.json"
        lines = [
            f"Python：{sys.version.split()[0]}  ({sys.executable})",
            f"平台：{platform.platform()}",
            f"PySide6：{PySide6.__version__}    Qt：{qVersion()}",
            f"NumPy：{numpy.__version__}    Pillow：{PIL.__version__}",
            f"插件目录：{self.app.plugins.default_dir}",
            f"配置文件：{config_path}",
            "环境变量：QCORE_WATERMARK_PLUGIN_DIR / QCORE_WATERMARK_GUI_CONFIG",
        ]
        env_label = QLabel("\n".join(lines))
        env_label.setObjectName("muted")
        env_label.setWordWrap(True)
        env_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        env_card.body.addWidget(env_label)
        env_btns = QHBoxLayout()
        env_btns.setSpacing(8)
        self.open_plugin_dir_btn = make_button("打开插件目录", "secondary", lambda: self._open(self.app.plugins.default_dir))
        self.open_python_dir_btn = make_button("打开项目 Python 目录", "secondary",
                                               lambda: self._open(Path(__file__).resolve().parents[2]))
        for button in (self.open_plugin_dir_btn, self.open_python_dir_btn):
            env_btns.addWidget(button)
        env_btns.addStretch(1)
        env_card.body.addLayout(env_btns)
        body.addWidget(env_card)

        ex_card = Card("示例插件源码")
        example_text = make_text_edit("", readonly=True)
        example_text.setLineWrapMode(example_text.LineWrapMode.NoWrap)
        example_text.setPlainText(EXAMPLE_SHOW)
        example_text.setMinimumHeight(230)
        ex_card.body.addWidget(example_text)
        body.addWidget(ex_card)
        body.addStretch(1)

    # ------------------------------------------------------------------ 版本记录
    @staticmethod
    def _version_sort_key(version: str) -> tuple[int, ...]:
        try:
            return parse_version(version)
        except ValueError:
            return (0,)

    def _display_entries(self) -> list[dict[str, Any]]:
        local_by = {str(entry.get("version", "")).strip(): entry for entry in VERSION_HISTORY}
        online_by = {item.version: item for item in self._online_releases if item.version}
        versions = set(local_by) | set(online_by)
        ordered = sorted(versions, key=self._version_sort_key, reverse=True)
        entries: list[dict[str, Any]] = []
        for version in ordered:
            local = local_by.get(version)
            online = online_by.get(version)
            local_items = [str(item).strip() for item in (local or {}).get("items", ()) if str(item).strip()]
            if online is not None:
                parsed = format_release_notes(online.body)
                # Release 正文为空或仅有一行标题时，保留内置的详细更新条目。
                if parsed and (len(parsed) >= 2 or not local_items or len(parsed) >= len(local_items)):
                    items = parsed
                else:
                    items = local_items
                local_summary = str((local or {}).get("summary", "")).strip()
                summary = local_summary or online.name or (items[0].lstrip("•▍ ") if items else "GitHub Release 更新内容")
                date = online.published_at or str((local or {}).get("date", "")).strip()
                source = "GitHub Releases"
                url = online.html_url
            else:
                items = local_items
                summary = str((local or {}).get("summary", "")).strip()
                date = str((local or {}).get("date", "")).strip()
                source = "内置记录"
                url = ""
            entries.append({
                "version": version,
                "date": date,
                "summary": summary,
                "items": items,
                "source": source,
                "html_url": url,
            })
        return entries

    def _render_changelog(self) -> None:
        while self.changelog_layout.count():
            item = self.changelog_layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
        entries = self._display_entries()
        self.changelog_entries = []
        for index, entry in enumerate(entries):
            version = entry["version"]
            section = QWidget()
            section_layout = QVBoxLayout(section)
            section_layout.setContentsMargins(0, 0, 0, 0)
            section_layout.setSpacing(4)

            head = QHBoxLayout()
            head.setContentsMargins(0, 0, 0, 0)
            head.setSpacing(8)
            version_label = make_label(f"v{version}" if version else "", "section")
            head.addWidget(version_label)
            if version == __version__:
                head.addWidget(make_label("当前版本", "groupBadge"))
            if entry["date"]:
                head.addWidget(make_label(entry["date"], "muted"))
            head.addWidget(make_label(entry["source"], "muted"))
            head.addStretch(1)
            section_layout.addLayout(head)

            if entry["summary"]:
                summary_label = QLabel(entry["summary"])
                summary_label.setObjectName("subtitle")
                summary_label.setWordWrap(True)
                summary_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
                section_layout.addWidget(summary_label)
            if entry["items"]:
                lines = []
                for raw_item in entry["items"]:
                    text = str(raw_item).strip()
                    if text.startswith("◦ "):
                        lines.append("  " + text)
                    elif text.startswith(("• ", "▍")):
                        lines.append(text)
                    elif text:
                        lines.append(f"• {text}")
                content_label = QLabel("\n".join(lines))
                content_label.setWordWrap(True)
                content_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
                section_layout.addWidget(content_label)

            self.changelog_layout.addWidget(section)
            if index < len(entries) - 1:
                separator = QFrame()
                separator.setFrameShape(QFrame.Shape.NoFrame)
                separator.setFixedHeight(1)
                separator.setObjectName("changelogSeparator")
                self.changelog_layout.addWidget(separator)
            self.changelog_entries.append({
                "version": version,
                "date": entry["date"],
                "summary": entry["summary"],
                "items": entry["items"],
                "source": entry["source"],
                "html_url": entry["html_url"],
                "widget": section,
            })

    def _refresh_status_style(self, label: QLabel) -> None:
        style = label.style()
        if style is not None:
            style.unpolish(label)
            style.polish(label)
        label.update()

    def _set_changelog_status(self, text: str, kind: str = "muted") -> None:
        self.changelog_status_label.setText(text)
        self.changelog_status_label.setObjectName(kind)
        self._refresh_status_style(self.changelog_status_label)

    def _sync_releases(self) -> None:
        if self._releases_syncing:
            return
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        self._releases_syncing = True
        self._set_changelog_status("正在从 GitHub Releases 同步全部版本更新内容…", "muted")
        self.sync_releases_btn.setEnabled(False)

        def worker() -> list[ReleaseInfo]:
            return fetch_releases()

        started = self.run_task("同步 GitHub Releases", worker, on_success=self._on_releases_synced,
                                on_error=self._on_releases_error, cancelable=False)
        if not started:
            self._releases_syncing = False
            self.sync_releases_btn.setEnabled(True)
            self._set_changelog_status("无法启动同步任务（可能已有任务在运行）", "error")

    def _on_releases_synced(self, releases: Any) -> None:
        self._releases_syncing = False
        self.sync_releases_btn.setEnabled(True)
        self._online_releases = [item for item in (releases or []) if isinstance(item, ReleaseInfo)]
        self._render_changelog()
        online_versions = {item.version for item in self._online_releases}
        local_only = sum(1 for entry in self.changelog_entries if entry["version"] not in online_versions)
        if not online_versions:
            self._set_changelog_status("GitHub Releases 暂无已发布版本，当前显示内置版本记录。", "warning")
            self.toast("GitHub Releases 暂无已发布版本", "warning")
            return
        message = f"已从 GitHub Releases 同步 {len(online_versions)} 个版本更新内容"
        if local_only:
            message += f"，其余 {local_only} 个版本显示内置记录"
        self._set_changelog_status(message + "。", "success")
        self.toast(message, "success")
        self.log(f"已同步 GitHub Releases：{len(online_versions)} 个版本")

    def _on_releases_error(self, exc: Exception, tb: str) -> None:
        self._releases_syncing = False
        self.sync_releases_btn.setEnabled(True)
        self._set_changelog_status(f"同步 GitHub Releases 失败：{exc}；当前保留内置版本记录。", "error")
        self.toast(f"同步 GitHub Releases 失败：{exc}", "warning")
        self.log(f"同步 GitHub Releases 失败：{exc}")

    def _open_releases_page(self) -> None:
        import webbrowser
        try:
            webbrowser.open(RELEASES_URL)
        except Exception:  # noqa: BLE001
            pass
        self.log(f"打开发布页：{RELEASES_URL}")

    def _open(self, path: Path) -> None:
        try:
            path.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
        open_path_external(path)
