"""插件中心页签（PySide6）：管理插件目录、查看已加载插件/工具/钩子、执行插件工具、安装示例插件与卸载插件。"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QAbstractItemView, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QMessageBox,
    QPlainTextEdit, QSizePolicy, QTreeWidget, QTreeWidgetItem, QVBoxLayout, QWidget,
)

from .common import (
    BaseTab, ImagePreview, copy_to_clipboard, make_button, make_label, make_columns_resizable,
    make_scroll_body, make_text_edit, open_path_external, set_active,
)
from .plugins import EXAMPLE_PLUGIN_SOURCE, HOOK_EVENTS, ToolInfo


API_DOC = """插件开放接口（在插件 .py 文件中定义 register(api)）

可用 API：
  api.register_tool(name, callback, description="", group="插件")
      callback(api) 在后台线程执行，只做计算/文件处理，不要直接操作 Qt 控件；
      可返回文本、字典（可含 text/image/path）或 PIL.Image，由主线程展示
  api.register_tab(title, factory, description="")
      factory(parent, api) -> 在 parent 上构建 PySide6 界面并返回 parent 即可；
      可自由使用 PySide6 控件与核心 API
  api.register_hook(event, callback)
      事件：image_loaded(path)、result(kind, data)、task_started(title)、
            task_finished(title, data)、app_ready()
  api.watermark / api.blind / api.attack / api.recovery   核心模块
  api.current_image_path、api.root、api.log(text)、api.refresh()

插件目录：
  ~/.qcore_watermark/plugins/*.py
  以及环境变量 QCORE_WATERMARK_PLUGIN_DIR 指定的目录（可用 os.pathsep 分隔多个）
  也可在“插件环境”中添加自定义插件目录并持久化，或点击“添加插件文件…”加载任意位置的 .py 文件。
  选中插件后点击“卸载选中插件”：插件目录内的文件会被删除；手动添加的外部文件仅从列表移除。

插件环境：
  在插件中心“插件环境”可自定义环境变量（每行 KEY=VALUE，加载插件前写入 os.environ），
  插件中可直接读 os.environ，或通过 api.environment / api.get_env("KEY", default) 读取。
  自定义目录与环境变量保存在 GUI 配置文件（plugins.directories / plugins.environment）。

最小示例：
  from PySide6.QtWidgets import QLabel, QVBoxLayout

  def register(api):
      def hello(plugin_api):
          return {"text": "Hello from plugin"}
      api.register_tool("问候", hello, group="示例")

      def build_tab(parent, plugin_api):
          layout = QVBoxLayout(parent)
          layout.addWidget(QLabel("Hello Plugin"))
          return parent
      api.register_tab("示例页签", build_tab)
"""


class PluginsTab(BaseTab):
    title = "插件中心"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._tools: list[ToolInfo] = []
        self._build_ui()
        self.refresh()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.addWidget(make_label("插件中心（开放式扩展）", "title"))
        sub = make_label("插件可以用纯 Python 注册新工具、新页签和事件钩子，扩展图形界面与自动化流程。", "hint")
        sub.setWordWrap(True)
        body.addWidget(sub)
        self.summary_label = make_label("", "muted")
        self.summary_label.setWordWrap(True)
        body.addWidget(self.summary_label)

        tools = QHBoxLayout()
        tools.setSpacing(8)
        self.reload_btn = make_button("重新加载插件", "primary", self._reload)
        self.add_plugin_btn = make_button("添加插件文件…", "secondary", self._add_plugin_file)
        self.uninstall_btn = make_button("卸载选中插件", "secondary", self._uninstall_selected)
        self.uninstall_btn.setToolTip("删除插件目录内的插件文件并重新加载；手动添加的外部插件仅从列表移除")
        set_active(self.uninstall_btn, False)
        self.install_example_btn = make_button("安装示例插件", "secondary", self._install_example)
        self.open_dir_btn = make_button("打开插件目录", "secondary", self._open_dir)
        for b in (self.reload_btn, self.add_plugin_btn, self.uninstall_btn,
                  self.install_example_btn, self.open_dir_btn):
            tools.addWidget(b)
        tools.addStretch(1)
        body.addLayout(tools)
        self.dir_label = make_label("", "muted")
        self.dir_label.setWordWrap(True)
        self.dir_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        body.addWidget(self.dir_label)

        env_card = _SectionCard("插件环境")
        env_card.body.addWidget(make_label(
            "自定义插件目录（持久化到 GUI 配置，与默认目录、环境变量 QCORE_WATERMARK_PLUGIN_DIR、启动参数合并加载）", "muted"))
        self.extra_dir_tree = QTreeWidget()
        self.extra_dir_tree.setColumnCount(1)
        self.extra_dir_tree.setHeaderLabels(["自定义插件目录"])
        self.extra_dir_tree.setRootIsDecorated(False)
        self.extra_dir_tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.extra_dir_tree.setFixedHeight(72)
        self.extra_dir_tree.itemSelectionChanged.connect(self._update_remove_dir_state)
        env_card.body.addWidget(self.extra_dir_tree)
        dir_btns = QHBoxLayout()
        dir_btns.setSpacing(8)
        self.add_dir_btn = make_button("添加插件目录…", "secondary", self._add_plugin_dir)
        self.remove_dir_btn = make_button("移除选中目录", "secondary", self._remove_plugin_dir)
        set_active(self.remove_dir_btn, False)
        dir_btns.addWidget(self.add_dir_btn)
        dir_btns.addWidget(self.remove_dir_btn)
        dir_btns.addStretch(1)
        env_card.body.addLayout(dir_btns)
        env_card.body.addWidget(make_label(
            "插件环境变量（每行 KEY=VALUE，加载插件前写入进程环境；支持 api.get_env）", "muted"))
        self.env_edit = make_text_edit("每行一个 KEY=VALUE，例如 API_KEY=xxx", readonly=False)
        self.env_edit.setFixedHeight(66)
        env_card.body.addWidget(self.env_edit)
        env_btns = QHBoxLayout()
        env_btns.setSpacing(8)
        self.save_env_btn = make_button("保存插件环境", "primary", self._save_environment)
        env_btns.addWidget(self.save_env_btn)
        env_btns.addWidget(make_label("保存后自动重新加载插件", "hint"))
        env_btns.addStretch(1)
        env_card.body.addLayout(env_btns)
        body.addWidget(env_card)

        main = QGridLayout()
        main.setHorizontalSpacing(10)
        main.setVerticalSpacing(8)
        body.addLayout(main)
        left_card = _SectionCard("已加载插件")
        right_card = _SectionCard("插件工具结果")
        main.addWidget(left_card, 0, 0)
        main.addWidget(right_card, 0, 1)
        main.setColumnStretch(0, 3)
        main.setColumnStretch(1, 2)

        self.plugin_tree = QTreeWidget()
        self.plugin_tree.setColumnCount(4)
        self.plugin_tree.setHeaderLabels(["插件", "状态", "说明", "路径"])
        self.plugin_tree.setRootIsDecorated(False)
        self.plugin_tree.setAlternatingRowColors(True)
        self.plugin_tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.plugin_tree.setMinimumHeight(160)
        self.plugin_tree.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        make_columns_resizable(self.plugin_tree, [100, 60, 140, 200])
        self.plugin_tree.itemDoubleClicked.connect(self._on_plugin_double_click)
        self.plugin_tree.itemSelectionChanged.connect(self._update_uninstall_state)
        self.plugin_tree.setToolTip("双击插件行查看详情与错误信息；选中后可点击“卸载选中插件”")
        left_card.body.addWidget(self.plugin_tree)

        self.preview_holder = QWidget()
        self.preview_holder.setFixedHeight(160)
        ph = QVBoxLayout(self.preview_holder)
        ph.setContentsMargins(0, 0, 0, 0)
        self.preview = ImagePreview(self.preview_holder, min_height=150)
        ph.addWidget(self.preview)
        right_card.body.addWidget(self.preview_holder)
        rbtns = QHBoxLayout()
        self.copy_result_btn = make_button("复制结果", "secondary", self._copy_result)
        self.clear_result_btn = make_button("清空结果", "secondary", self._clear_result)
        rbtns.addWidget(self.copy_result_btn)
        rbtns.addWidget(self.clear_result_btn)
        rbtns.addStretch(1)
        right_card.body.addLayout(rbtns)
        self.result_text = make_text_edit("", readonly=True)
        self.result_text.setFixedHeight(110)
        right_card.body.addWidget(self.result_text)

        tools_card = _SectionCard("已注册工具")
        body.addWidget(tools_card)
        self.tool_tree = QTreeWidget()
        self.tool_tree.setColumnCount(4)
        self.tool_tree.setHeaderLabels(["工具名称", "分组", "来自插件", "说明"])
        self.tool_tree.setRootIsDecorated(False)
        self.tool_tree.setAlternatingRowColors(True)
        self.tool_tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.tool_tree.setFixedHeight(150)
        make_columns_resizable(self.tool_tree, [160, 90, 130, 240])
        self.tool_tree.itemDoubleClicked.connect(lambda *_: self._run_selected())
        tools_card.body.addWidget(self.tool_tree)
        trow = QHBoxLayout()
        self.run_tool_btn = make_button("执行选中工具", "primary", self._run_selected)
        trow.addWidget(self.run_tool_btn)
        trow.addWidget(make_label("双击工具也可执行", "hint"))
        trow.addStretch(1)
        tools_card.body.addLayout(trow)

        doc_card = _SectionCard("插件开发说明")
        self.doc_text = make_text_edit("", readonly=True)
        self.doc_text.setPlainText(API_DOC)
        self.doc_text.setFixedHeight(220)
        doc_card.body.addWidget(self.doc_text)
        body.addWidget(doc_card)
        body.addStretch(1)

    # ------------------------------------------------------------------ 数据刷新
    def refresh(self) -> None:
        manager = self.app.plugins
        dirs = manager.directories
        manual = [str(p) for p in manager.manual_files]
        text = "  |  ".join([str(d) for d in dirs] + manual)
        self.dir_label.setText("插件目录：" + (text or "（无）"))
        self.extra_dir_tree.clear()
        for directory in manager.configured_dirs():
            item = QTreeWidgetItem([str(directory)])
            item.setData(0, Qt.ItemDataRole.UserRole, str(directory))
            self.extra_dir_tree.addTopLevelItem(item)
        self._update_remove_dir_state()
        self.env_edit.setPlainText(
            "\n".join(f"{k}={v}" for k, v in sorted(manager.environment.items())))
        self.plugin_tree.clear()
        self._update_uninstall_state()
        failed = 0
        for rec in manager.records:
            status = "已加载" if rec.error is None else "失败"
            if rec.error is not None:
                failed += 1
            item = QTreeWidgetItem([
                rec.name, status, rec.description or "—",
                str(rec.path) + (f"  [{rec.error}]" if rec.error else ""),
            ])
            item.setData(0, Qt.ItemDataRole.UserRole, rec)
            item.setToolTip(2, rec.description or "")
            item.setToolTip(3, str(rec.path) + (f"\n{rec.error}" if rec.error else ""))
            self.plugin_tree.addTopLevelItem(item)
        self.tool_tree.clear()
        self._tools = list(manager.tools)
        for idx, tool in enumerate(self._tools):
            item = QTreeWidgetItem([tool.name, tool.group, tool.plugin_name, tool.description or "—"])
            item.setData(0, Qt.ItemDataRole.UserRole, idx)
            item.setToolTip(3, tool.description or "")
            self.tool_tree.addTopLevelItem(item)
        self.summary_label.setText(
            f"插件：已加载 {len(manager.records) - failed} / 共 {len(manager.records)} 个"
            + (f" · 加载失败 {failed} 个（双击插件行查看错误）" if failed else "")
            + f" · 已注册工具 {len(self._tools)} 个 · 插件页签 {len(manager.tabs)} 个"
        )
        if failed:
            self.log(f"插件中心：{failed} 个插件加载失败，可双击插件行查看错误详情")

    refresh_view = refresh

    def _update_uninstall_state(self) -> None:
        has_selection = bool(self.plugin_tree.selectedItems()) or self.plugin_tree.currentItem() is not None
        set_active(self.uninstall_btn, has_selection)

    def _update_remove_dir_state(self) -> None:
        has_selection = (bool(self.extra_dir_tree.selectedItems())
                         or self.extra_dir_tree.currentItem() is not None)
        set_active(self.remove_dir_btn, has_selection)

    def _add_plugin_dir(self) -> None:
        directory = QFileDialog.getExistingDirectory(self, "选择自定义插件目录", str(Path.home()))
        if not directory:
            return
        try:
            path = self.app.plugins.add_configured_dir(Path(directory))
            self.app.plugins.save_configuration()
            self._reload()
            self.log(f"已添加自定义插件目录：{path}")
            self.toast(f"已添加插件目录：{path}", "success")
        except Exception as exc:  # noqa: BLE001
            self.result_text.setPlainText(f"添加插件目录失败：{exc}")
            self.toast(f"添加插件目录失败：{exc}", "error")

    def _remove_plugin_dir(self) -> None:
        item = self.extra_dir_tree.currentItem()
        if item is None:
            selected = self.extra_dir_tree.selectedItems()
            item = selected[0] if selected else None
        if item is None:
            self.toast("请先在“自定义插件目录”中选中要移除的目录", "warning")
            return
        directory = item.data(0, Qt.ItemDataRole.UserRole)
        if not directory:
            return
        try:
            removed = self.app.plugins.remove_configured_dir(Path(directory))
            if not removed:
                return
            self.app.plugins.save_configuration()
            self._reload()
            summary = f"已移除自定义插件目录：{directory}（不删除目录内文件）"
            self.result_text.setPlainText(summary)
            self.log(summary)
            self.toast("已移除自定义插件目录", "success")
        except Exception as exc:  # noqa: BLE001
            self.result_text.setPlainText(f"移除插件目录失败：{exc}")
            self.toast(f"移除插件目录失败：{exc}", "error")

    def _save_environment(self) -> None:
        env: dict[str, str] = {}
        errors: list[str] = []
        for raw in self.env_edit.toPlainText().splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                errors.append(f"环境变量格式应为 KEY=VALUE：{line}")
                continue
            key, value = line.split("=", 1)
            key = key.strip()
            if not key:
                errors.append(f"环境变量名不能为空：{line}")
                continue
            env[key] = value.strip()
        if errors:
            message = "\n".join(errors)
            self.result_text.setPlainText("插件环境保存失败：\n" + message)
            self.toast("插件环境格式错误，请检查 KEY=VALUE", "error")
            self.log("插件环境保存失败：" + "；".join(errors))
            return
        try:
            self.app.plugins.set_environment(env)
            self.app.plugins.save_configuration()
            self._reload()
            summary = f"插件环境已保存：{len(env)} 个环境变量；自定义插件目录 {len(self.app.plugins.configured_dirs())} 个"
            self.result_text.setPlainText(summary)
            self.log(summary)
            self.toast("插件环境已保存并重新加载插件", "success")
        except ValueError as exc:
            self.result_text.setPlainText(f"插件环境保存失败：{exc}")
            self.toast(f"插件环境保存失败：{exc}", "error")

    def _uninstall_selected(self) -> None:
        item = self.plugin_tree.currentItem()
        if item is None:
            selected = self.plugin_tree.selectedItems()
            item = selected[0] if selected else None
        if item is None:
            self.toast("请先在“已加载插件”中选中要卸载的插件", "warning")
            return
        rec = item.data(0, Qt.ItemDataRole.UserRole)
        if rec is None:
            return
        manager = self.app.plugins
        managed = manager.is_managed_path(rec.path)
        if managed:
            if rec.path.exists():
                detail = f"将删除插件文件：\n{rec.path}\n\n并重新加载插件列表。"
            else:
                detail = "插件文件已不存在，将从已加载插件列表中移除。"
        else:
            detail = (f"该插件来自手动添加的外部文件：\n{rec.path}\n\n"
                      "仅从插件列表移除，不删除原文件。")
        reply = QMessageBox.question(
            self, "卸载插件", f"确定卸载插件“{rec.name}”吗？\n\n{detail}",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No,
        )
        if reply != QMessageBox.StandardButton.Yes:
            return
        try:
            outcome = manager.uninstall_record(rec)
            self.app.refresh_plugins_ui()
            self.refresh()
            summary = (f"已卸载插件：{outcome['name']}（已删除插件文件）" if outcome["removed_file"]
                       else f"已卸载插件：{outcome['name']}（已从列表移除）")
            self.result_text.setPlainText(summary + f"\n路径：{outcome['path']}")
            self.preview.clear()
            self.log(summary + f"：{outcome['path']}")
            self.toast(summary, "success")
        except Exception as exc:  # noqa: BLE001
            self.result_text.setPlainText(f"卸载失败：{exc}")
            self.log(f"卸载插件失败：{exc}")
            self.toast(f"卸载失败：{exc}", "error")

    def _on_plugin_double_click(self, item: QTreeWidgetItem, _column: int) -> None:
        rec = item.data(0, Qt.ItemDataRole.UserRole) if item is not None else None
        if rec is None:
            return
        lines = [
            f"插件：{rec.name}",
            f"状态：{'已加载' if rec.error is None else '失败'}",
            f"路径：{rec.path}",
            f"说明：{rec.description or '（无）'}",
        ]
        if rec.error:
            lines.extend(["", "加载错误：", rec.error])
        self.result_text.setPlainText("\n".join(lines))
        self.log(f"查看插件详情：{rec.name}")

    def _copy_result(self) -> None:
        text = self.result_text.toPlainText().strip()
        if not text:
            self.toast("暂无结果可复制", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制插件结果", "success")

    def _clear_result(self) -> None:
        self.result_text.clear()
        self.preview.clear()
        self.toast("已清空插件结果")

    def _open_dir(self) -> None:
        manager = self.app.plugins
        manager.default_dir.mkdir(parents=True, exist_ok=True)
        open_path_external(manager.default_dir)

    def _reload(self) -> None:
        self.app.plugins.load_all()
        self.refresh()
        self.app.refresh_plugins_ui()
        failed = sum(1 for rec in self.app.plugins.records if rec.error is not None)
        if failed:
            self.toast(f"插件已重新加载，其中 {failed} 个失败（双击插件行查看原因）", "warning")
        else:
            self.toast("插件已重新加载", "success")

    def _add_plugin_file(self) -> None:
        path, _ = QFileDialog.getOpenFileName(self, "选择 Python 插件文件", str(Path.home()),
                                              "Python 插件 (*.py);;所有文件 (*)")
        if not path:
            return
        try:
            self.app.plugins.add_manual_file(Path(path))
            self._reload()
            rec = next((r for r in self.app.plugins.records if str(r.path) == str(Path(path).resolve())), None)
            if rec is None:
                self.toast("插件文件已加入列表，但未能加载", "warning")
            elif rec.error:
                self.result_text.setPlainText(f"插件加载失败：{rec.error}")
                self.toast("插件加载失败，错误详情已显示在结果区", "error")
                self.log(f"插件加载失败：{rec.error}")
            else:
                self.log(f"插件文件已加载：{path}")
                self.toast("插件文件已加载", "success")
        except Exception as exc:  # noqa: BLE001
            self.result_text.setPlainText(f"加载失败：{exc}")
            self.toast(f"加载失败：{exc}", "error")

    def _install_example(self) -> None:
        target = self.app.plugins.default_dir / "example_plugin.py"
        if target.exists():
            reply = QMessageBox.question(self, "覆盖确认", f"示例插件已存在：\n{target}\n是否覆盖？",
                                         QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                                         QMessageBox.StandardButton.No)
            if reply != QMessageBox.StandardButton.Yes:
                return
        try:
            path = self.app.plugins.install_example()
            self._reload()
            self.log(f"示例插件已写入：{path}")
            self.toast(f"示例插件已安装：{path}", "success")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"安装失败：{exc}", "error")

    def _run_selected(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        item = self.tool_tree.currentItem()
        if item is None:
            selected = self.tool_tree.selectedItems()
            item = selected[0] if selected else None
        if item is None:
            self.toast("请先在“已注册工具”中选中一个工具", "warning")
            return
        idx = item.data(0, Qt.ItemDataRole.UserRole)
        try:
            tool = self._tools[int(idx)]
        except Exception:  # noqa: BLE001
            return
        if not hasattr(self.app.plugins, "run_tool"):
            self.toast("当前插件管理器不支持执行工具", "warning")
            return
        self.log(f"执行插件工具：{tool.plugin_name} / {tool.name}")
        self.result_text.setPlainText(f"正在执行：{tool.plugin_name} / {tool.name} …")

        def worker():
            return self.app.plugins.run_tool(tool)

        started = self.run_task(f"插件工具：{tool.name}", worker, on_success=self._on_tool_result,
                                on_error=lambda exc, tb: self._on_tool_error(exc, tb))
        if not started:
            self.result_text.setPlainText("任务启动失败")

    def _on_tool_result(self, result: Any) -> None:
        lines = []
        image = None
        if isinstance(result, Image.Image):
            image = result
            lines.append(f"返回图片：{result.width} × {result.height}")
        elif isinstance(result, dict):
            if "text" in result and result["text"] is not None:
                lines.append(str(result["text"]))
            if "message" in result and result["message"] is not None:
                lines.append(str(result["message"]))
            img = result.get("image")
            if isinstance(img, Image.Image):
                image = img
                lines.append(f"返回图片：{img.width} × {img.height}")
            elif isinstance(img, (str, Path)) and Path(img).exists():
                image = str(img)
                lines.append(f"返回图片路径：{img}")
            p = result.get("path")
            if isinstance(p, (str, Path)) and Path(p).exists():
                lines.append(f"返回路径：{p}")
                if image is None:
                    try:
                        Image.open(p).verify()
                        image = str(p)
                    except Exception:  # noqa: BLE001
                        pass
            extra = {k: v for k, v in result.items() if k not in ("text", "message", "image", "path")}
            if extra:
                try:
                    lines.append(json.dumps(extra, ensure_ascii=False, default=str))
                except Exception:  # noqa: BLE001
                    lines.append(str(extra))
        elif result is not None:
            lines.append(str(result))
        if not lines:
            lines.append("（工具执行完成，无返回内容）")
        self.result_text.setPlainText("\n".join(lines))
        if image is not None:
            self.preview.set_image(image)
        else:
            self.preview.clear()
        self.log("插件工具执行完成")
        self.toast("插件工具执行完成", "success")

    def _on_tool_error(self, exc: Exception, tb: str) -> None:
        self.result_text.setPlainText(f"插件工具执行失败：{exc}\n\n{tb}")
        self.log(f"插件工具执行失败：{exc}\n{tb}")
        self.toast(f"插件工具执行失败：{exc}", "error")


class _SectionCard(QWidget):
    """带标题边框的简单卡片，供插件页使用。"""

    def __init__(self, title: str, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setObjectName("card")
        layout = QVBoxLayout(self)
        layout.setContentsMargins(12, 10, 12, 10)
        layout.setSpacing(6)
        title_label = make_label(title, "section")
        title_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        layout.addWidget(title_label)
        self.body = layout
