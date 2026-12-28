"""目录 / 图片统一选择对话框（PySide6），以及递归遍历目录图片的纯工具函数。"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Iterable, List, Optional, Sequence, Tuple

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QAbstractItemView, QDialog, QHBoxLayout, QHeaderView, QLabel, QLineEdit,
    QPushButton, QTreeWidget, QTreeWidgetItem, QVBoxLayout, QWidget,
)

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff", ".gif", ".heic"}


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


class ImageAndDirectoryChooser(QDialog):
    """统一选择目录和图片的模态对话框（支持多选目录、图片及子目录递归）。"""

    def __init__(self, parent: Optional[QWidget] = None, theme: Optional[QWidget] = None,
                 initial_dir: Optional[str] = None) -> None:
        super().__init__(parent)
        self.setWindowTitle("选择目录或图片（支持多选）")
        self.resize(780, 580)
        self.result: List[Tuple[str, str]] = []
        start = Path(initial_dir).expanduser() if initial_dir else Path.home()
        if initial_dir and Path(initial_dir).is_file():
            start = Path(initial_dir).parent
        if not start.is_dir():
            start = Path.home()
        self.current_dir: Path = start.resolve()
        self._rows: dict[int, Tuple[str, bool]] = {}
        self._items: List[QTreeWidgetItem] = []

        outer = QVBoxLayout(self)
        outer.setContentsMargins(14, 12, 14, 12)
        outer.setSpacing(8)
        title = QLabel("选择目录或图片（支持多选）")
        title.setObjectName("section")
        outer.addWidget(title)
        tip = QLabel("勾选“递归遍历子目录”后，选中的目录会展开其中所有子目录内的图片；也可点击“添加当前目录全部图片”。")
        tip.setObjectName("muted")
        tip.setWordWrap(True)
        outer.addWidget(tip)

        nav = QHBoxLayout()
        nav.setSpacing(6)
        self.up_btn = QPushButton("上级目录")
        self.up_btn.clicked.connect(self._go_up)
        nav.addWidget(self.up_btn)
        self.browse_btn = QPushButton("输入目录…")
        self.browse_btn.clicked.connect(self._browse_directory)
        nav.addWidget(self.browse_btn)
        self.path_edit = QLineEdit(str(self.current_dir))
        self.path_edit.returnPressed.connect(self._go_entry)
        nav.addWidget(self.path_edit, 1)
        self.go_btn = QPushButton("转到")
        self.go_btn.clicked.connect(self._go_entry)
        nav.addWidget(self.go_btn)
        self.refresh_btn = QPushButton("刷新")
        self.refresh_btn.clicked.connect(self._reload)
        nav.addWidget(self.refresh_btn)
        outer.addLayout(nav)

        self.tree = QTreeWidget()
        self.tree.setColumnCount(3)
        self.tree.setHeaderLabels(["名称", "类型", "大小"])
        self.tree.setRootIsDecorated(False)
        self.tree.setAlternatingRowColors(True)
        self.tree.setSelectionMode(QAbstractItemView.SelectionMode.ExtendedSelection)
        self.tree.header().setSectionResizeMode(0, QHeaderView.ResizeMode.Stretch)
        self.tree.header().setSectionResizeMode(1, QHeaderView.ResizeMode.ResizeToContents)
        self.tree.header().setSectionResizeMode(2, QHeaderView.ResizeMode.ResizeToContents)
        self.tree.itemDoubleClicked.connect(self._on_double_click)
        self.tree.itemSelectionChanged.connect(self._update_status)
        outer.addWidget(self.tree, 1)

        status_row = QHBoxLayout()
        self.status_label = QLabel("")
        self.status_label.setObjectName("muted")
        self.status_label.setWordWrap(True)
        status_row.addWidget(self.status_label, 1)
        self.select_images_btn = QPushButton("全选图片")
        self.select_images_btn.clicked.connect(self._select_all_images)
        status_row.addWidget(self.select_images_btn)
        outer.addLayout(status_row)

        action_row = QHBoxLayout()
        action_row.setSpacing(8)
        self.recursive_cb = QPushButton("递归遍历子目录：开")
        self.recursive_cb.setCheckable(True)
        self.recursive_cb.setChecked(True)
        self.recursive_cb.toggled.connect(self._on_recursive_toggled)
        action_row.addWidget(self.recursive_cb)
        action_row.addStretch(1)
        self.add_current_btn = QPushButton("添加当前目录全部图片")
        self.add_current_btn.clicked.connect(self._add_current_recursive)
        action_row.addWidget(self.add_current_btn)
        self.cancel_btn = QPushButton("取消")
        self.cancel_btn.clicked.connect(self.reject)
        action_row.addWidget(self.cancel_btn)
        self.add_selected_btn = QPushButton("添加选中项（目录递归）")
        self.add_selected_btn.setObjectName("primary")
        self.add_selected_btn.clicked.connect(self._add_selected)
        action_row.addWidget(self.add_selected_btn)
        outer.addLayout(action_row)

        self._navigate(self.current_dir)

    # ------------------------------------------------------------------ 导航
    def _on_recursive_toggled(self, checked: bool) -> None:
        self.recursive_cb.setText(f"递归遍历子目录：{'开' if checked else '关'}")

    def _navigate(self, path: str | Path) -> bool:
        target = Path(path).expanduser()
        if not target.exists() or not target.is_dir():
            self.status_label.setText(f"目录不存在或不可访问：{target}")
            return False
        try:
            self.current_dir = target.resolve()
        except OSError:
            self.current_dir = target
        self.path_edit.setText(str(self.current_dir))
        self._reload()
        return True

    def _go_up(self) -> None:
        self._navigate(self.current_dir.parent)

    def _go_entry(self) -> None:
        self._navigate(self.path_edit.text().strip())

    def _browse_directory(self) -> None:
        from PySide6.QtWidgets import QFileDialog as _QFileDialog
        chosen = _QFileDialog.getExistingDirectory(self, "选择目录", str(self.current_dir))
        if chosen:
            self._navigate(chosen)

    def _reload(self) -> None:
        self.tree.clear()
        self._rows.clear()
        self._items.clear()
        rows: List[Tuple[Path, bool]] = []
        try:
            entries = sorted(self.current_dir.iterdir(), key=lambda p: p.name.casefold())
        except OSError as exc:
            self.status_label.setText(f"无法读取目录：{exc}")
            return
        for entry in entries:
            if entry.name.startswith("."):
                continue
            try:
                if entry.is_dir():
                    if entry.is_symlink() or _is_skipped_dir(entry.name):
                        continue
                    rows.append((entry, True))
                elif entry.is_file() and entry.suffix.lower() in IMAGE_EXTS:
                    rows.append((entry, False))
            except OSError:
                continue
        subs = sum(1 for _p, is_dir in rows if is_dir)
        imgs = len(rows) - subs
        for path, is_dir in rows:
            size_text = ""
            if not is_dir:
                try:
                    size_text = _format_size(path.stat().st_size)
                except OSError:
                    size_text = ""
            item = QTreeWidgetItem([path.name, "文件夹" if is_dir else "图片", size_text])
            item.setData(0, Qt.ItemDataRole.UserRole, (str(path), is_dir))
            self.tree.addTopLevelItem(item)
            self._items.append(item)
        self.info_counts = (subs, imgs)
        self._update_status()

    def _update_status(self) -> None:
        subs, imgs = getattr(self, "info_counts", (0, 0))
        selected = len(self.tree.selectedItems())
        base = f"当前目录：{subs} 个子目录，{imgs} 张图片"
        if selected:
            base += f"    已选 {selected} 项"
        base += "（非图片文件不显示）"
        try:
            self.status_label.setText(base)
        except Exception:  # noqa: BLE001
            pass

    # ------------------------------------------------------------------ 交互
    def _on_double_click(self, item: QTreeWidgetItem, _column: int) -> None:
        data = item.data(0, Qt.ItemDataRole.UserRole)
        if not data:
            return
        path_str, is_dir = data
        if is_dir:
            self._navigate(path_str)
        else:
            self.result = [(str(Path(path_str).resolve()), Path(path_str).name)]
            self.accept()

    def _select_all_images(self) -> None:
        self.tree.clearSelection()
        for item in self._items:
            data = item.data(0, Qt.ItemDataRole.UserRole)
            if data and not data[1]:
                item.setSelected(True)
        self._update_status()

    def _collect_selected(self) -> List[Tuple[str, str]]:
        selected: List[Tuple[str, bool]] = []
        for item in self.tree.selectedItems():
            data = item.data(0, Qt.ItemDataRole.UserRole)
            if data:
                selected.append((str(data[0]), bool(data[1])))
        return selection_entries(selected, recursive=bool(self.recursive_cb.isChecked()))

    def _add_selected(self) -> None:
        entries = self._collect_selected()
        if not entries:
            self.status_label.setText("没有可添加的图片：请先选中图片或包含图片的目录（可勾选递归遍历子目录）")
            return
        self.result = entries
        self.accept()

    def _add_current_recursive(self) -> None:
        entries = directory_image_entries(self.current_dir, recursive=bool(self.recursive_cb.isChecked()))
        if not entries:
            self.status_label.setText("当前目录（及子目录）下没有找到支持的图片文件")
            return
        self.result = entries
        self.accept()

    def show(self) -> List[Tuple[str, str]]:  # noqa: D401 - 保持与旧接口一致
        self.exec()
        return self.result
