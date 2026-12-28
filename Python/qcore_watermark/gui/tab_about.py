"""关于页签：功能概览、环境信息、目录路径与开放接口说明。"""

from __future__ import annotations

import platform
import sys
from pathlib import Path

from tkinter import messagebox, ttk
import tkinter as tk

import numpy
import PIL

from .. import __version__
from .common import BaseTab, PathPicker, ScrollableFrame, make_text, open_path_external
from .plugins import EXAMPLE_PLUGIN_SOURCE


ABOUT_TEXT = """QcoreScanKit 图片水印工具（跨平台 Python 版）

功能概览：
• 生成水印：默认载体 / 已有图片载体，标准 DCT / 抗攻击盲水印 / 自动选择，强度、仅亮度，实时容量显示，一键复制 Python 代码与 CLI 命令。
• 提取水印：自动（DCT → 盲水印/扩展）、仅固定帧盲水印、仅标准 DCT（含四方向旋转回退），盲水印高级参数（d1/d2/密码/快速模式/仅亮度/自适应强度），结果可复制、保存 JSON。
• 盲水印 / 自由水印：固定帧盲水印生成与提取；自由水印支持原始字符串、0/1 比特流、整张灰度水印图片的嵌入与提取。
• 攻击模拟：crop、crop_pixels、resize、bright、shelter、salt_pepper、rotate、cut_height、cut_width、cut_screenshot、pad_to_size、tile_to_size，可攻击后自动提取验证。
• 几何恢复：无原图裁剪自动恢复（普通 / 旋转感知 / 超时控制）、无原图缩放+旋转联合搜索（固定帧，支持缩放/带填充角小角度旋转/90°+缩放）、旋转自动恢复、透视自动恢复、原图+模板裁剪匹配、手动旋转/透视恢复。
• 批量处理：统一目录/图片选择器（同时多选目录与图片、自动递归子目录、跳过隐藏目录）、列表排序与空状态、按“所选目录名/子目录”保留输出结构、覆盖/跳过/冲突重命名、进度与取消、只看失败/跳过、失败重试、结果导出 JSON/CSV（含相对路径与耗时）。
• 容量与 JSON：按像素尺寸实时容量查询、常用尺寸预设、载荷占用检查与一键带入生成页、上传元数据（traceId/uploadTime 按本地时区）构造、紧凑 JSON 与按容量逐项裁剪。
• 插件中心：扫描插件目录、添加任意 .py 插件、安装示例插件、重新加载、执行插件工具、插件加载失败详情查看；支持注册自定义工具、页签与事件钩子。
• 脚本控制台：内置核心模块命名空间、保留变量、捕获输出、运行历史与恢复、示例片段，可执行任意 Python 脚本。
• 界面体验：明/暗主题、统一字体与配色、可滚动页面、右上角非阻塞提示、内联参数校验、快捷键 Cmd/Ctrl+Enter 执行当前主操作、Cmd/Ctrl+L 聚焦路径输入框、配置持久化（主题/窗口/最近目录/参数）。

跨端一致性：
Python 实现与 iOS QcoreScanKit 算法保持对齐，包含确定性载体渲染、DCT 标准水印、盲水印固定帧/核心重复帧/扩展自由水印、紧凑 JSON 裁剪与几何恢复等能力。

插件开发：
在 ~/.qcore_watermark/plugins/ 放置 .py 文件并定义 register(api)，即可注册工具/页签/钩子。
也可通过环境变量 QCORE_WATERMARK_PLUGIN_DIR 或界面“添加插件文件…”扩展。
"""

EXAMPLE_SHOW = """示例插件源码（安装后可修改并重新加载）：

""" + EXAMPLE_PLUGIN_SOURCE


class AboutTab(BaseTab):
    title = "设置与关于"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme)
        scroll.pack(fill="both", expand=True)
        body = scroll.inner

        ttk.Label(body, text="QcoreScanKit 图片水印 GUI", style="Title.TLabel").pack(anchor="w")
        ttk.Label(body, text=f"版本 {__version__}  ·  跨平台 Python / Tkinter 图形界面",
                  style="Subtitle.TLabel").pack(anchor="w", pady=(2, 12))

        # 设置
        settings_box = ttk.Labelframe(body, text="界面与默认设置", padding=10)
        settings_box.pack(fill="x", pady=(0, 10))
        theme_row = ttk.Frame(settings_box)
        theme_row.pack(fill="x")
        ttk.Label(theme_row, text="主题").pack(side="left")
        self.theme_var = tk.StringVar(value="")
        self.theme_label = ttk.Label(theme_row, textvariable=self.theme_var, style="Accent.TLabel")
        self.theme_label.pack(side="left", padx=(12, 12))
        ttk.Button(theme_row, text="切换明暗主题", style="Small.TButton",
                   command=self._toggle_theme).pack(side="left")
        config_path = self.config.path if self.config is not None else Path.home() / ".qcore_watermark" / "gui_config.json"
        ttk.Label(settings_box, text=f"配置文件：{config_path}", style="Muted.TLabel",
                  wraplength=840, justify="left").pack(anchor="w", pady=(8, 0))

        self._loading_settings = True
        out_row = ttk.Frame(settings_box)
        out_row.pack(fill="x", pady=(8, 0))
        self.default_out_picker = PathPicker(out_row, self.theme, "默认输出目录", mode="dir",
                                             on_change=self._on_default_out_changed)
        self.default_out_picker.pack(fill="x")
        default_out = ""
        if self.config is not None:
            default_out = str(self.config.get("default_output_dir", "") or "")
        if default_out:
            self.default_out_picker.set(default_out)

        btns = ttk.Frame(settings_box)
        btns.pack(fill="x", pady=(10, 4))
        ttk.Button(btns, text="环境自检", style="Accent.TButton",
                   command=self._run_self_check).pack(side="left")
        ttk.Button(btns, text="清除最近目录", style="Small.TButton",
                   command=self._clear_recent).pack(side="left", padx=(8, 0))
        ttk.Button(btns, text="恢复默认设置", style="Small.TButton",
                   command=self._reset_settings).pack(side="left", padx=(6, 0))
        ttk.Button(btns, text="打开配置目录", style="Small.TButton",
                   command=self._open_config_dir).pack(side="left", padx=(6, 0))
        ttk.Label(settings_box, text="说明：主题、窗口尺寸、最近目录、生成/提取/批量/攻击页参数会自动保存；修改默认输出目录后，新建任务优先使用该目录。",
                  style="Muted.TLabel", wraplength=840, justify="left").pack(anchor="w", pady=(2, 0))
        self.check_text = make_text(settings_box, self.theme, height=6, wrap="word")
        self.check_text.pack(fill="x", pady=(6, 0))
        self.check_text.insert("1.0", "点击“环境自检”检查 Tk、Pillow、NumPy 与水印核心模块是否可用。\n")
        self.check_text.configure(state="disabled")
        self._loading_settings = False
        self._update_theme_label()

        info_box = ttk.Labelframe(body, text="运行环境", padding=10)
        info_box.pack(fill="x", pady=(0, 10))
        tk_ver = self.tk.call("info", "patchlevel")
        lines = [
            f"Python：{sys.version.split()[0]}  ({sys.executable})",
            f"平台：{platform.platform()}",
            f"Tk：{tk_ver}",
            f"NumPy：{numpy.__version__}    Pillow：{PIL.__version__}",
            f"插件目录：{self.app.plugins.default_dir}",
            f"配置文件：{self.config.path if self.config is not None else (Path.home() / '.qcore_watermark' / 'gui_config.json')}",
            f"环境变量：QCORE_WATERMARK_PLUGIN_DIR / QCORE_WATERMARK_GUI_CONFIG",
        ]
        ttk.Label(info_box, text="\n".join(lines), style="PanelMuted.TLabel", justify="left",
                  wraplength=840).pack(anchor="w")

        btns = ttk.Frame(body)
        btns.pack(fill="x", pady=(0, 10))
        ttk.Button(btns, text="打开插件目录", command=lambda: self._open(self.app.plugins.default_dir)).pack(side="left")
        ttk.Button(btns, text="打开项目 Python 目录", command=lambda: self._open(Path(__file__).resolve().parents[2])).pack(
            side="left", padx=(8, 0))
        ttk.Button(btns, text="切换明暗主题", command=self._toggle_theme).pack(side="left", padx=(8, 0))

        about_box = ttk.Labelframe(body, text="功能说明", padding=10)
        about_box.pack(fill="x", pady=(0, 10))
        about_text = make_text(about_box, self.theme, height=18, wrap="word")
        about_text.pack(fill="both", expand=True)
        about_text.insert("1.0", ABOUT_TEXT)
        about_text.configure(state="disabled")

        example_box = ttk.Labelframe(body, text="示例插件源码", padding=10)
        example_box.pack(fill="both", expand=True)
        example_text = make_text(example_box, self.theme, height=18, wrap="none")
        example_text.pack(fill="both", expand=True)
        example_text.insert("1.0", EXAMPLE_SHOW)
        example_text.configure(state="disabled")
        self._update_theme_label()

    def _open(self, path: Path):
        try:
            path.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
        open_path_external(path)
    def on_theme_changed(self):
        self._update_theme_label()

    def _update_theme_label(self):
        if hasattr(self, "theme_var"):
            self.theme_var.set("深色" if self.app.theme.name == "dark" else "浅色")

    def _toggle_theme(self):
        self.app.toggle_theme()
        self._update_theme_label()
        self.toast("已切换主题", kind="success")

    def _on_default_out_changed(self, value: str):
        if getattr(self, "_loading_settings", False) or self.config is None:
            return
        self.config.set("default_output_dir", value.strip())
        self.config.save()

    def _clear_recent(self):
        if self.config is None:
            return
        self.config.clear_recent_dirs()
        self.config.save()
        self.toast("已清除最近目录记录", kind="success")
        self.log("已清除最近目录记录")

    def _reset_settings(self):
        if self.config is None:
            return
        if not messagebox.askyesno("恢复默认设置", "将恢复主题、窗口尺寸、最近目录以及各页签默认参数。\n是否继续？", parent=self):
            return
        self.config.reset()
        self.config.set("last_tab", "about")
        self.config.save()
        self.app.theme.set(self.config.get("theme", "light"))
        self.app.refresh_theme()
        self._loading_settings = True
        try:
            self.default_out_picker.set("")
        finally:
            self._loading_settings = False
        self._update_theme_label()
        self.toast("已恢复默认设置（主题与默认目录立即生效，其余页签参数下次启动生效）", kind="success", duration=3600)
        self.log("已恢复默认设置")

    def _open_config_dir(self):
        if self.config is None:
            return
        parent = self.config.path.parent
        try:
            parent.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
        open_path_external(parent)

    def _run_self_check(self):
        results: list[str] = []

        def check(name: str, func):
            try:
                detail = func()
                results.append(f"[通过] {name}" + (f"：{detail}" if detail else ""))
            except Exception as exc:  # noqa: BLE001
                results.append(f"[失败] {name}：{exc}")

        check("Tkinter / Tk", lambda: self.tk.call("info", "patchlevel"))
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
        self.check_text.configure(state="normal")
        self.check_text.delete("1.0", "end")
        self.check_text.insert("1.0", "\n".join(results) + "\n")
        self.check_text.configure(state="disabled")
        failed = any(line.startswith("[失败]") for line in results)
        self.toast("环境自检完成" + ("：存在失败项" if failed else "：全部通过"),
                   kind="warning" if failed else "success")
        self.log("环境自检结果：\n" + "\n".join(results))
