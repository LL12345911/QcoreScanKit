"""目录 / 图片统一选择对话框，以及递归遍历目录图片的工具函数。"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Iterable, List, Sequence, Tuple

from tkinter import filedialog, ttk
import tkinter as tk

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff", ".gif"}


def _is_skipped_dir(name: str) -> bool:
    return name.startswith(".") or name == "__pycache__"


def scan_directory_images(directory: str | Path, recursive: bool = True,
                          image_exts: Iterable[str] = IMAGE_EXTS) -> List[Path]:
    """扫描目录下支持的图片文件；recursive=True 时递归遍历所有子目录。

    - 跳过隐藏目录 / 隐藏文件 / __pycache__ 以及符号链接目录，避免循环与系统垃圾目录；
    - 返回结果为绝对路径，按目录层级和文件名排序，保证输出顺序稳定。
    """
    root = Path(directory).expanduser()
    if not root.exists() or not root.is_dir():
        return []
    root = root.resolve()
    exts = {str(ext).lower() for ext in image_exts}
    results: List[Path] = []
    if recursive:
        for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
            base = Path(dirpath)
            dirnames[:] = sorted(
                (d for d in dirnames
                 if not _is_skipped_dir(d) and not (base / d).is_symlink()),
                key=str.casefold,
            )
            for name in sorted(filenames, key=str.casefold):
                if name.startswith("."):
                    continue
                candidate = base / name
                if candidate.suffix.lower() in exts and candidate.is_file():
                    results.append(candidate)
    else:
        for candidate in sorted(root.iterdir(), key=lambda p: p.name.casefold()):
            if candidate.name.startswith("."):
                continue
            if candidate.is_file() and candidate.suffix.lower() in exts:
                results.append(candidate)
    return results


def directory_image_entries(directory: str | Path, recursive: bool = True) -> List[Tuple[str, str]]:
    """返回某个目录下图片的 `(绝对路径, 相对输出路径)` 列表。

    相对输出路径以所选目录名作为第一层（例如选择 /data/photos 时，
    /data/photos/2026/a.png -> photos/2026/a.png），用于批量生成时保持子目录结构。
    """
    root = Path(directory).expanduser()
    if not root.exists() or not root.is_dir():
        return []
    root = root.resolve()
    root_name = root.name or "root"
    entries: List[Tuple[str, str]] = []
    seen: set[str] = set()
    for image_path in scan_directory_images(root, recursive=recursive):
        resolved = str(image_path.resolve())
        if resolved in seen:
            continue
        seen.add(resolved)
        rel = (Path(root_name) / image_path.relative_to(root)).as_posix()
        entries.append((resolved, rel))
    return entries


def selection_entries(items: Sequence[Tuple[str, bool]], recursive: bool = True) -> List[Tuple[str, str]]:
    """把选择结果（`(路径, 是否目录)`）展开为 `(绝对路径, 相对输出路径)` 列表。

    - 目录会按 recursive 选项递归遍历子目录并展开其中的全部图片；
    - 图片文件按文件名作为相对输出路径；
    - 自动按绝对路径去重，目录优先处理，同一张图片被目录和单独文件同时选中时只保留一次。
    """
    entries: List[Tuple[str, str]] = []
    seen: set[str] = set()
    ordered = sorted(items, key=lambda item: (not bool(item[1]), str(item[0])))
    for raw_path, is_dir in ordered:
        path = Path(raw_path).expanduser()
        if not path.exists():
            continue
        path = path.resolve()
        if is_dir and path.is_dir():
            for abs_path, rel_path in directory_image_entries(path, recursive=recursive):
                if abs_path not in seen:
                    seen.add(abs_path)
                    entries.append((abs_path, rel_path))
        elif path.is_file() and path.suffix.lower() in IMAGE_EXTS:
            abs_path = str(path)
            if abs_path not in seen:
                seen.add(abs_path)
                entries.append((abs_path, path.name))
    return entries


def merge_entries(existing_rels: dict[str, str],
                  new_entries: Sequence[Tuple[str, str]]) -> Tuple[List[Tuple[str, str]], int]:
    """合并去重已有映射与新增条目，返回 `(实际新增列表, 新增数量)`。"""
    added: List[Tuple[str, str]] = []
    for abs_path, rel_path in new_entries:
        resolved = str(Path(abs_path).resolve())
        if resolved in existing_rels:
            continue
        existing_rels[resolved] = rel_path
        added.append((resolved, rel_path))
    return added, len(added)


def _format_size(size: int) -> str:
    value = float(size)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024.0 or unit == "GB":
            return f"{int(value)} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024.0
    return f"{size} B"


class ImageAndDirectoryChooser(tk.Toplevel):
    """统一选择目录和图片的模态对话框（支持多选目录、图片及子目录递归）。"""

    def __init__(self, parent: tk.Misc, theme, initial_dir: str | None = None,
                 title: str = "选择目录和图片（递归子目录）"):
        super().__init__(parent)
        self.parent = parent
        self.theme = theme
        self.result: List[Tuple[str, str]] = []
        self.title(title)
        self.geometry("860x580")
        self.minsize(680, 460)
        pal = self.theme.palette
        self.configure(bg=pal["bg"])
        try:
            self.transient(parent.winfo_toplevel())
        except tk.TclError:
            pass
        start = Path(initial_dir).expanduser() if initial_dir else Path.home()
        if not start.exists() or not start.is_dir():
            start = Path.home()
        self.current_dir: Path = start.resolve()
        self._rows: dict[str, Tuple[str, bool]] = {}
        self._build()
        self._navigate(self.current_dir)
        self.protocol("WM_DELETE_WINDOW", self._cancel)
        self.bind("<Escape>", lambda _e: self._cancel())
        self.update_idletasks()
        self._center_over_parent()

    def _center_over_parent(self) -> None:
        try:
            parent = self.parent.winfo_toplevel()
            px, py = parent.winfo_rootx(), parent.winfo_rooty()
            pw, ph = parent.winfo_width(), parent.winfo_height()
            w, h = self.winfo_width(), self.winfo_height()
            x = max(0, px + (pw - w) // 2)
            y = max(0, py + (ph - h) // 2)
            self.geometry(f"{w}x{h}+{x}+{y}")
        except tk.TclError:
            pass

    # ------------------------------------------------------------------ UI
    def _build(self) -> None:
        outer = ttk.Frame(self, padding=12)
        outer.pack(fill="both", expand=True)

        ttk.Label(outer, text="选择目录或图片（支持多选）", style="Section.TLabel").pack(anchor="w")
        ttk.Label(
            outer,
            text="双击文件夹进入；按住 Command/Ctrl 或 Shift 可同时多选目录与图片；"
                 "所选目录会按“递归遍历子目录”选项自动查找其中全部图片，并按目录结构输出。",
            style="Muted.TLabel", wraplength=800, justify="left",
        ).pack(anchor="w", pady=(2, 8))

        nav = ttk.Frame(outer)
        nav.pack(fill="x", pady=(0, 8))
        ttk.Button(nav, text="上级目录", command=self._go_up).pack(side="left")
        ttk.Button(nav, text="选择目录…", command=self._browse_directory).pack(side="left", padx=(6, 0))
        self.path_var = tk.StringVar(value=str(self.current_dir))
        self.path_entry = ttk.Entry(nav, textvariable=self.path_var)
        self.path_entry.pack(side="left", fill="x", expand=True, padx=(8, 6))
        self.path_entry.bind("<Return>", lambda _e: self._go_entry())
        ttk.Button(nav, text="转到", command=self._go_entry).pack(side="left")
        ttk.Button(nav, text="刷新", command=self._reload).pack(side="left", padx=(6, 0))

        tree_wrap = ttk.Frame(outer)
        tree_wrap.pack(fill="both", expand=True)
        self.tree = ttk.Treeview(tree_wrap, columns=("name", "kind", "size"),
                                 show="headings", selectmode="extended", height=16)
        self.tree.heading("name", text="名称")
        self.tree.heading("kind", text="类型")
        self.tree.heading("size", text="大小")
        self.tree.column("name", width=520, stretch=True)
        self.tree.column("kind", width=90, stretch=False, anchor="center")
        self.tree.column("size", width=110, stretch=False, anchor="e")
        vsb = ttk.Scrollbar(tree_wrap, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=vsb.set)
        self.tree.pack(side="left", fill="both", expand=True)
        vsb.pack(side="right", fill="y")
        self.tree.bind("<Double-1>", self._on_double_click)
        self.tree.bind("<<TreeviewSelect>>", lambda _e: self._update_status())
        self.tree.bind("<Return>", lambda _e: self._add_selected())

        status_row = ttk.Frame(outer)
        status_row.pack(fill="x", pady=(8, 6))
        self.status_var = tk.StringVar(value="")
        ttk.Label(status_row, textvariable=self.status_var, style="Muted.TLabel").pack(side="left", fill="x", expand=True)

        action_row = ttk.Frame(outer)
        action_row.pack(fill="x")
        self.recursive_var = tk.BooleanVar(value=True)
        ttk.Checkbutton(action_row, text="递归遍历子目录", variable=self.recursive_var).pack(side="left")
        ttk.Button(action_row, text="取消", command=self._cancel).pack(side="right")
        ttk.Button(action_row, text="添加选中项（目录递归）", style="Accent.TButton",
                   command=self._add_selected).pack(side="right", padx=(0, 8))
        ttk.Button(action_row, text="添加当前目录全部图片…", command=self._add_current_recursive).pack(
            side="right", padx=(0, 8))
        ttk.Button(action_row, text="全选图片", command=self._select_all_images).pack(side="right", padx=(0, 8))

    # ------------------------------------------------------------------ 数据加载
    def _reload(self) -> None:
        self._navigate(self.current_dir)

    def _go_entry(self) -> None:
        self._navigate(self.path_var.get().strip())

    def _go_up(self) -> None:
        parent = self.current_dir.parent
        if parent != self.current_dir:
            self._navigate(parent)

    def _browse_directory(self) -> None:
        chosen = filedialog.askdirectory(parent=self, title="选择目录", initialdir=str(self.current_dir))
        if chosen:
            self._navigate(chosen)

    def _navigate(self, directory: str | Path) -> None:
        path = Path(directory).expanduser()
        try:
            if not path.exists() or not path.is_dir():
                self.status_var.set(f"目录不存在：{path}")
                try:
                    self.bell()
                except tk.TclError:
                    pass
                return
            path = path.resolve()
            subdirs: List[Path] = []
            images: List[Path] = []
            for item in sorted(path.iterdir(), key=lambda p: p.name.casefold()):
                if item.name.startswith("."):
                    continue
                try:
                    if item.is_dir() and not item.is_symlink():
                        subdirs.append(item)
                    elif item.is_file() and item.suffix.lower() in IMAGE_EXTS:
                        images.append(item)
                except OSError:
                    continue
        except OSError as exc:
            self.status_var.set(f"无法读取目录：{exc}")
            return
        self.current_dir = path
        self.path_var.set(str(path))
        self.tree.delete(*self.tree.get_children())
        self._rows.clear()
        idx = 0
        for folder in subdirs:
            iid = str(idx)
            idx += 1
            self._rows[iid] = (str(folder), True)
            self.tree.insert("", "end", iid=iid, values=(folder.name, "文件夹", ""))
        for image in images:
            iid = str(idx)
            idx += 1
            self._rows[iid] = (str(image), False)
            try:
                size_text = _format_size(image.stat().st_size)
            except OSError:
                size_text = ""
            self.tree.insert("", "end", iid=iid, values=(image.name, "图片", size_text))
        self.info_counts = (len(subdirs), len(images))
        self._update_status()

    def _update_status(self) -> None:
        subs, imgs = getattr(self, "info_counts", (0, 0))
        selected = len(self.tree.selection())
        base = f"当前目录：{subs} 个子目录，{imgs} 张图片"
        if selected:
            base += f"    已选 {selected} 项"
        base += "（非图片文件不显示）"
        self.status_var.set(base)

    # ------------------------------------------------------------------ 交互
    def _on_double_click(self, event) -> None:
        row_id = self.tree.identify_row(event.y)
        if not row_id:
            return
        info = self._rows.get(row_id)
        if not info:
            return
        path_str, is_dir = info
        if is_dir:
            self._navigate(path_str)
        else:
            self.result = [(str(Path(path_str).resolve()), Path(path_str).name)]
            self._close()

    def _select_all_images(self) -> None:
        image_iids = [iid for iid, (_path, is_dir) in self._rows.items() if not is_dir]
        if image_iids:
            self.tree.selection_set(image_iids)
        self._update_status()

    def _collect_selected(self) -> List[Tuple[str, str]]:
        selected = []
        for iid in self.tree.selection():
            info = self._rows.get(iid)
            if info:
                selected.append(info)
        return selection_entries(selected, recursive=bool(self.recursive_var.get()))

    def _add_selected(self) -> None:
        entries = self._collect_selected()
        if not entries:
            self.status_var.set("没有可添加的图片：请先选中图片或包含图片的目录（可勾选递归遍历子目录）")
            try:
                self.bell()
            except tk.TclError:
                pass
            return
        self.result = entries
        self._close()

    def _add_current_recursive(self) -> None:
        entries = directory_image_entries(self.current_dir, recursive=bool(self.recursive_var.get()))
        if not entries:
            self.status_var.set("当前目录（及子目录）下没有找到支持的图片文件")
            try:
                self.bell()
            except tk.TclError:
                pass
            return
        self.result = entries
        self._close()

    def _cancel(self) -> None:
        self.result = []
        self._close()

    def _close(self) -> None:
        try:
            self.grab_release()
        except tk.TclError:
            pass
        self.destroy()

    def show(self) -> List[Tuple[str, str]]:
        try:
            self.grab_set()
        except tk.TclError:
            pass
        self.wait_window(self)
        return self.result