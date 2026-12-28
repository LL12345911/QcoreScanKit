"""插件中心页签：管理插件目录、查看已加载插件/工具/钩子、执行插件工具并安装示例插件。"""

from __future__ import annotations

import json
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .common import BaseTab, ImagePreview, ScrollableFrame, copy_to_clipboard, make_text, open_path_external
from .plugins import EXAMPLE_PLUGIN_SOURCE, HOOK_EVENTS, ToolInfo


API_DOC = """插件开放接口（在插件 .py 文件中定义 register(api)）

可用 API：
  api.register_tool(name, callback, description="", group="插件")
      callback(api) 在后台线程执行，只做计算/文件处理，不要直接操作 Tk 控件；
      可返回文本、字典（可含 text/image/path）或 PIL.Image，由主线程展示
  api.register_tab(title, factory, description="")
      factory(parent, api) -> 返回一个 ttk.Frame 作为新页签，可自由使用 Tkinter/ttk 与核心 API
  api.register_hook(event, callback)
      事件：image_loaded(path)、result(kind, data)、task_started(title)、
            task_finished(title, data)、app_ready()
  api.watermark / api.blind / api.attack / api.recovery   核心模块
  api.current_image_path、api.root、api.log(text)、api.refresh()

插件目录：
  ~/.qcore_watermark/plugins/*.py
  以及环境变量 QCORE_WATERMARK_PLUGIN_DIR 指定的目录（可用 os.pathsep 分隔多个）
  也可点击“添加插件文件…”加载任意位置的 .py 文件。

最小示例：
  def register(api):
      def hello(plugin_api):
          return {"text": "Hello from plugin"}
      api.register_tool("问候", hello, group="示例")
"""


class PluginsTab(BaseTab):
    title = "插件中心"

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme, padding=0)
        scroll.pack(fill="both", expand=True)
        outer = ttk.Frame(scroll.inner, padding=20)
        outer.pack(fill="both", expand=True)
        ttk.Label(outer, text="插件中心（开放式扩展）", style="Title.TLabel").pack(anchor="w")
        ttk.Label(outer, text="插件可以用纯 Python 注册新工具、新页签和事件钩子，扩展图形界面与自动化流程。",
                  style="Subtitle.TLabel", wraplength=860, justify="left").pack(anchor="w", pady=(2, 4))
        self.summary_var = tk.StringVar(value="")
        ttk.Label(outer, textvariable=self.summary_var, style="Muted.TLabel",
                  wraplength=860, justify="left").pack(anchor="w", pady=(0, 6))

        dir_row = ttk.Frame(outer)
        dir_row.pack(fill="x", pady=(0, 6))
        ttk.Button(dir_row, text="重新加载插件", style="Accent.TButton", command=self._reload).pack(side="left")
        ttk.Button(dir_row, text="添加插件文件…", command=self._add_plugin_file).pack(side="left", padx=(8, 0))
        ttk.Button(dir_row, text="安装示例插件", command=self._install_example).pack(side="left", padx=(8, 0))
        ttk.Button(dir_row, text="打开插件目录", command=self._open_dir).pack(side="left", padx=(8, 0))
        ttk.Label(outer, text="插件目录：", style="Muted.TLabel").pack(anchor="w")
        self.dir_var = tk.StringVar(value="")
        ttk.Label(outer, textvariable=self.dir_var, style="Muted.TLabel", wraplength=860,
                  justify="left").pack(anchor="w", pady=(0, 8))

        main = ttk.Frame(outer)
        main.pack(fill="x", pady=(0, 8))
        main.columnconfigure(0, weight=3)
        main.columnconfigure(1, weight=2)
        left = ttk.Frame(main)
        left.grid(row=0, column=0, sticky="nsew", padx=(0, 12))
        right = ttk.Frame(main)
        right.grid(row=0, column=1, sticky="nsew")

        # 已加载插件
        pl_box = ttk.Labelframe(left, text="已加载插件", padding=8)
        pl_box.pack(fill="x")
        wrap = ttk.Frame(pl_box)
        wrap.pack(fill="both", expand=True)
        wrap.rowconfigure(0, weight=1)
        wrap.columnconfigure(0, weight=1)
        self.plugin_tree = ttk.Treeview(wrap, columns=("name", "status", "desc", "path"), show="headings", height=4)
        for col, text, width in (("name", "插件", 100), ("status", "状态", 60),
                                 ("desc", "说明", 140), ("path", "路径", 200)):
            self.plugin_tree.heading(col, text=text)
            self.plugin_tree.column(col, width=width, stretch=(col in ("desc", "path")))
        ysb = ttk.Scrollbar(wrap, orient="vertical", command=self.plugin_tree.yview)
        xsb = ttk.Scrollbar(wrap, orient="horizontal", command=self.plugin_tree.xview)
        self.plugin_tree.configure(yscrollcommand=ysb.set, xscrollcommand=xsb.set)
        self.plugin_tree.grid(row=0, column=0, sticky="nsew")
        ysb.grid(row=0, column=1, sticky="ns")
        xsb.grid(row=1, column=0, sticky="ew")
        self.plugin_tree.bind("<Double-1>", self._on_plugin_double_click)

        # 已注册工具（整行展示，避免被预览区挤占）
        tl_box = ttk.Labelframe(outer, text="已注册工具", padding=8)
        tl_box.pack(fill="x", pady=(0, 8))
        wrap2 = ttk.Frame(tl_box)
        wrap2.pack(fill="both", expand=True)
        wrap2.rowconfigure(0, weight=1)
        wrap2.columnconfigure(0, weight=1)
        self.tool_tree = ttk.Treeview(wrap2, columns=("name", "group", "plugin", "desc"), show="headings", height=4)
        for col, text, width in (("name", "工具名称", 160), ("group", "分组", 90),
                                 ("plugin", "来自插件", 130), ("desc", "说明", 300)):
            self.tool_tree.heading(col, text=text)
            self.tool_tree.column(col, width=width, stretch=(col == "desc"))
        ysb2 = ttk.Scrollbar(wrap2, orient="vertical", command=self.tool_tree.yview)
        xsb2 = ttk.Scrollbar(wrap2, orient="horizontal", command=self.tool_tree.xview)
        self.tool_tree.configure(yscrollcommand=ysb2.set, xscrollcommand=xsb2.set)
        self.tool_tree.grid(row=0, column=0, sticky="nsew")
        ysb2.grid(row=0, column=1, sticky="ns")
        xsb2.grid(row=1, column=0, sticky="ew")
        self.tool_tree.bind("<Double-1>", lambda *_: self._run_selected())
        tools_btn = ttk.Frame(tl_box)
        tools_btn.pack(fill="x", pady=(6, 0))
        ttk.Button(tools_btn, text="执行选中工具", style="Accent.TButton",
                   command=self._run_selected).pack(side="left")
        ttk.Label(tools_btn, text="双击工具也可执行", style="Muted.TLabel").pack(side="left", padx=(8, 0))

        # 右侧：结果与文档
        res_box = ttk.Labelframe(right, text="插件工具结果", padding=8)
        res_box.pack(fill="x", pady=(0, 8))
        self.preview = ImagePreview(res_box, self.theme, max_size=(260, 160))
        self.preview.pack(fill="x")
        res_tools = ttk.Frame(res_box)
        res_tools.pack(fill="x", pady=(6, 0))
        ttk.Button(res_tools, text="复制结果", style="Small.TButton", command=self._copy_result).pack(side="left")
        ttk.Button(res_tools, text="清空结果", style="Small.TButton", command=self._clear_result).pack(side="left", padx=(6, 0))
        self.result_text = make_text(res_box, self.theme, height=5)
        self.result_text.pack(fill="x", pady=(6, 0))

        doc_box = ttk.Labelframe(outer, text="插件开发说明", padding=8)
        doc_box.pack(fill="x")
        self.doc_text = make_text(doc_box, self.theme, height=9, wrap="word")
        self.doc_text.pack(fill="both", expand=True)
        self.doc_text.insert("1.0", API_DOC)
        self.doc_text.configure(state="disabled")

        self.refresh()

    def refresh(self):
        manager = self.app.plugins
        dirs = manager.directories
        manual = [str(p) for p in manager.manual_files]
        text = "  |  ".join([str(d) for d in dirs] + manual)
        self.dir_var.set(text or "（无）")
        self.plugin_tree.delete(*self.plugin_tree.get_children())
        failed = 0
        for rec in manager.records:
            status = "已加载" if rec.error is None else "失败"
            if rec.error is not None:
                failed += 1
            self.plugin_tree.insert("", "end", values=(
                rec.name, status, rec.description or "—",
                str(rec.path) + (f"  [{rec.error}]" if rec.error else ""),
            ))
        self.tool_tree.delete(*self.tool_tree.get_children())
        self._tools: list[ToolInfo] = list(manager.tools)
        for idx, tool in enumerate(self._tools):
            self.tool_tree.insert("", "end", iid=str(idx),
                                  values=(tool.name, tool.group, tool.plugin_name, tool.description or "—"))
        self.summary_var.set(
            f"插件：已加载 {len(manager.records) - failed} / 共 {len(manager.records)} 个"
            + (f" · 加载失败 {failed} 个（双击插件行查看错误）" if failed else "")
            + f" · 已注册工具 {len(self._tools)} 个 · 插件页签 {len(manager.tabs)} 个"
        )
        if failed:
            self.log(f"插件中心：{failed} 个插件加载失败，可双击插件行查看错误详情")

    def _on_plugin_double_click(self, _event=None):
        item = self.plugin_tree.focus()
        if not item:
            return
        values = self.plugin_tree.item(item, "values")
        if not values:
            return
        manager = self.app.plugins
        rec = next((r for r in manager.records if r.name == values[0]), None)
        lines = [
            f"插件：{values[0]}",
            f"状态：{values[1]}",
            f"路径：{rec.path if rec else values[3]}",
            f"说明：{rec.description if rec and rec.description else '（无）'}",
        ]
        if rec and rec.error:
            lines.append("")
            lines.append("加载错误：")
            lines.append(rec.error)
        self.result_text.delete("1.0", "end")
        self.result_text.insert("1.0", "\n".join(lines))
        self.log(f"查看插件详情：{values[0]}")

    def _copy_result(self):
        text = self.result_text.get("1.0", "end-1c").strip()
        if not text:
            self.toast("暂无结果可复制", kind="warning")
            return
        copy_to_clipboard(self, text)
        self.toast("已复制插件结果", kind="success")

    def _clear_result(self):
        self.result_text.delete("1.0", "end")
        self.preview.clear()
        self.toast("已清空插件结果")

    def _open_dir(self):
        manager = self.app.plugins
        manager.default_dir.mkdir(parents=True, exist_ok=True)
        open_path_external(manager.default_dir)

    def _reload(self):
        self.app.plugins.load_all()
        self.refresh()
        self.app.refresh_plugins_ui()
        failed = sum(1 for rec in self.app.plugins.records if rec.error is not None)
        if failed:
            self.toast(f"插件已重新加载，其中 {failed} 个失败（双击插件行查看原因）", kind="warning", duration=3600)
        else:
            self.toast("插件已重新加载", kind="success")

    def _add_plugin_file(self):
        path = filedialog.askopenfilename(parent=self, title="选择 Python 插件文件",
                                          filetypes=[("Python 插件", "*.py"), ("所有文件", "*.*")])
        if not path:
            return
        try:
            self.app.plugins.add_manual_file(Path(path))
            self._reload()
            rec = next((r for r in self.app.plugins.records if str(r.path) == str(Path(path).resolve())), None)
            if rec is None:
                self.toast("插件文件已加入列表，但未能加载", kind="warning")
            elif rec.error:
                self.result_text.delete("1.0", "end")
                self.result_text.insert("1.0", f"插件加载失败：{rec.error}")
                self.toast("插件加载失败，错误详情已显示在结果区", kind="error", duration=3600)
                self.log(f"插件加载失败：{rec.error}")
            else:
                self.log(f"插件文件已加载：{path}")
                self.toast("插件文件已加载", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.result_text.delete("1.0", "end")
            self.result_text.insert("1.0", f"加载失败：{exc}")
            self.toast(f"加载失败：{exc}", kind="error")

    def _install_example(self):
        target = self.app.plugins.default_dir / "example_plugin.py"
        if target.exists():
            if not messagebox.askyesno("覆盖确认", f"示例插件已存在：\n{target}\n是否覆盖？", parent=self):
                return
        try:
            path = self.app.plugins.install_example()
            self._reload()
            self.log(f"示例插件已写入：{path}")
            self.toast(f"示例插件已安装：{path}", kind="success", duration=3200)
        except Exception as exc:  # noqa: BLE001
            self.toast(f"安装失败：{exc}", kind="error")

    def _run_selected(self):
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", kind="warning")
            return
        sel = self.tool_tree.selection()
        if not sel:
            self.toast("请先在“已注册工具”中选中一个工具", kind="warning")
            return
        try:
            tool = self._tools[int(sel[0])]
        except Exception:  # noqa: BLE001
            return
        self.log(f"执行插件工具：{tool.plugin_name} / {tool.name}")
        self.result_text.delete("1.0", "end")
        self.result_text.insert("1.0", f"正在执行：{tool.plugin_name} / {tool.name} …")

        def worker():
            return self.app.plugins.run_tool(tool)

        self.run_task(f"插件工具：{tool.name}", worker, on_success=self._on_tool_result,
                      on_error=lambda exc, tb: self._on_tool_error(exc, tb))

    def _on_tool_result(self, result):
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
            extra = {k: v for k, v in result.items()
                     if k not in ("text", "message", "image", "path")}
            if extra:
                try:
                    lines.append(json.dumps(extra, ensure_ascii=False, default=str))
                except Exception:  # noqa: BLE001
                    lines.append(str(extra))
        elif result is not None:
            lines.append(str(result))
        if not lines:
            lines.append("（工具执行完成，无返回内容）")
        self.result_text.delete("1.0", "end")
        self.result_text.insert("1.0", "\n".join(lines))
        if image is not None:
            self.preview.set_image(image)
        else:
            self.preview.clear()
        self.log("插件工具执行完成")
        self.toast("插件工具执行完成", kind="success")

    def _on_tool_error(self, exc: Exception, tb: str):
        self.result_text.delete("1.0", "end")
        self.result_text.insert("1.0", f"插件工具执行失败：{exc}\n\n{tb}")
        self.log(f"插件工具执行失败：{exc}\n{tb}")
        self.toast(f"插件工具执行失败：{exc}", kind="error")