"""批量处理页签：批量提取/生成水印、递归添加目录、进度与取消、结果导出（PySide6）。"""

from __future__ import annotations

import csv
import hashlib
import json
import threading
import time
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from pathlib import Path
from typing import Any, Optional

import numpy as np
from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QAbstractItemView, QCheckBox, QComboBox, QFileDialog, QHBoxLayout,
    QLabel, QLineEdit, QProgressBar, QSpinBox, QSplitter, QStackedWidget, QTreeWidget,
    QTreeWidgetItem, QVBoxLayout, QWidget,
)

from .. import blind, watermark
from ..errors import ERR_CANCELLED, BlindWatermarkOptions, WatermarkOptions
from .._image import load_image
from .chooser import (
    IMAGE_EXTS, ImageAndDirectoryChooser, directory_image_entries, merge_entries,
)
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, asset_pixmap, copy_to_clipboard,
    first_image_path, is_image_path, make_button, make_columns_resizable, make_label,
    make_scroll_body, make_text_edit, open_path_external, save_image_smart, save_image_to_path,
    set_active,
)


class BatchTab(BaseTab):
    title = "批量处理"
    MIXED_FREE_MIN_CONFIDENCE = 0.62

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._files: list[str] = []
        self._rel_paths: dict[str, str] = {}
        self._results: list[dict[str, Any]] = []
        self._result_items: dict[int, dict[str, Any]] = {}
        self._gallery_cache: Optional[list[tuple[Path, dict, QTreeWidgetItem]]] = None
        self._last_export_path: Optional[str] = None
        self._sort_state: tuple[str, bool] = ("", False)
        self._last_browse_dir = str(Path.home())
        self._applying_config = False
        self._build_ui()
        self._apply_config()
        self._sync_operation()
        self.refresh_results_buttons()
        self._refresh_count()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)

        # 文件列表
        files_card = Card("待处理文件")
        btn_row = QHBoxLayout()
        btn_row.setSpacing(8)
        self.choose_btn = make_button("选择目录/图片…", "primary", self._choose_dir_or_images)
        self.add_files_btn = make_button("添加图片…", "secondary", self._add_files)
        self.add_dir_btn = make_button("添加目录…", "secondary", self._add_dir)
        self.remove_btn = make_button("移除选中", "secondary", self._remove_selected)
        self.clear_btn = make_button("清空", "secondary", self._clear_files)
        for btn in (self.choose_btn, self.add_files_btn, self.add_dir_btn, self.remove_btn, self.clear_btn):
            btn_row.addWidget(btn)
        btn_row.addStretch(1)
        self.count_label = make_label("已添加 0 个文件", "muted")
        btn_row.addWidget(self.count_label)
        files_card.body.addLayout(btn_row)

        self.file_stack = QStackedWidget()
        self.file_stack.setMinimumHeight(170)
        empty_page = QWidget()
        empty_layout = QVBoxLayout(empty_page)
        empty_layout.setSpacing(4)
        empty_layout.setContentsMargins(12, 4, 12, 8)
        empty_art = QLabel()
        empty_art.setAlignment(Qt.AlignmentFlag.AlignCenter)
        empty_art.setPixmap(asset_pixmap("empty_batch.png", 280, 115))
        empty_layout.addWidget(empty_art)
        self.empty_label = QLabel("尚未添加文件\n\n点击“选择目录/图片…”可同时选择目录与图片，并递归遍历子目录；也可以直接把图片或目录拖到窗口")
        self.empty_label.setObjectName("hint")
        self.empty_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.empty_label.setWordWrap(True)
        empty_layout.addWidget(self.empty_label)
        self.file_stack.addWidget(empty_page)

        self.file_tree = QTreeWidget()
        self.file_tree.setColumnCount(3)
        self.file_tree.setHeaderLabels(["文件名 ↕", "完整路径 ↕", "输出相对路径（生成时保留子目录）↕"])
        self.file_tree.setRootIsDecorated(False)
        self.file_tree.setAlternatingRowColors(True)
        self.file_tree.setSelectionMode(QAbstractItemView.SelectionMode.ExtendedSelection)
        make_columns_resizable(self.file_tree, [170, 300, 260])
        self.file_tree.header().setSectionsClickable(True)
        self.file_tree.header().sectionClicked.connect(self._on_header_clicked)
        self.file_tree.itemSelectionChanged.connect(self._refresh_count)
        self.file_stack.addWidget(self.file_tree)
        files_card.body.addWidget(self.file_stack)
        tip = make_label("提示：自动递归遍历子目录中的图片；点击列头可排序；“选择目录/图片…”统一窗口可多选目录与图片。",
                         "hint")
        tip.setWordWrap(True)
        files_card.body.addWidget(tip)
        body.addWidget(files_card)

        # 参数设置
        cfg_card = Card("批量操作设置")
        row1 = QHBoxLayout()
        row1.setSpacing(10)
        row1.addWidget(make_label("批量操作", "muted"))
        self.operation = QComboBox()
        self.operation.addItems(["批量提取水印", "批量生成水印"])
        self.operation.setMinimumWidth(150)
        self.operation.currentIndexChanged.connect(self._on_operation_changed)
        row1.addWidget(self.operation)
        self.gen_top_widget = QWidget()
        gen_top_layout = QHBoxLayout(self.gen_top_widget)
        gen_top_layout.setContentsMargins(0, 0, 0, 0)
        gen_top_layout.setSpacing(10)
        self.overwrite = QCheckBox("覆盖已存在输出文件")
        self.overwrite.toggled.connect(lambda _c: self._save_config())
        gen_top_layout.addWidget(self.overwrite)
        gen_top_layout.addSpacing(8)
        self.algorithm_widget = QWidget()
        algorithm_layout = QHBoxLayout(self.algorithm_widget)
        algorithm_layout.setContentsMargins(0, 0, 0, 0)
        algorithm_layout.setSpacing(10)
        algorithm_layout.addWidget(make_label("生成算法", "muted"))
        self.algorithm = QComboBox()
        self.algorithm.addItems(["自动（按长度）", "标准 DCT", "抗攻击盲水印"])
        self.algorithm.setMinimumWidth(140)
        self.algorithm.currentIndexChanged.connect(lambda _i: self._save_config())
        algorithm_layout.addWidget(self.algorithm)
        gen_top_layout.addWidget(self.algorithm_widget)
        gen_top_layout.addWidget(make_label("强度", "muted"))
        self.gen_strength = QSpinBox()
        self.gen_strength.setRange(8, 64)
        self.gen_strength.setValue(24)
        self.gen_strength.valueChanged.connect(lambda _v: self._save_config())
        gen_top_layout.addWidget(self.gen_strength)
        row1.addWidget(self.gen_top_widget)
        row1.addStretch(1)
        cfg_card.body.addLayout(row1)

        self.gen_payload_widget = QWidget()
        payload_kind_layout = QHBoxLayout(self.gen_payload_widget)
        payload_kind_layout.setContentsMargins(0, 0, 0, 0)
        payload_kind_layout.setSpacing(10)
        payload_kind_layout.addWidget(make_label("水印载荷类型", "muted"))
        self.batch_payload_kind = QComboBox()
        self.batch_payload_kind.addItems([
            "文本 / 元数据模板（固定帧或扩展水印）",
            "水印图片（自由水印，按灰度 >128 取比特）",
            "二进制文件（自由水印，按原始字节展开比特）",
        ])
        self.batch_payload_kind.setMinimumWidth(320)
        self.batch_payload_kind.currentIndexChanged.connect(self._on_batch_payload_kind_changed)
        payload_kind_layout.addWidget(self.batch_payload_kind, 1)
        cfg_card.body.addWidget(self.gen_payload_widget)

        row_opt = QHBoxLayout()
        row_opt.setSpacing(14)
        row_opt.addWidget(make_label("高级开关", "muted"))
        self.adaptive_cb = QCheckBox("adaptiveStrength")
        self.texture_vis_cb = QCheckBox("textureVisibility")
        self.frame_ecc_cb = QCheckBox("frameEcc（固定帧≤44字节）")
        self.saturation_cb = QCheckBox("saturationHeadroom")
        self.highlight_cb = QCheckBox("highlightHeadroom")
        self.downscale_cb = QCheckBox("downscaleRobust")
        self.geometry_cb = QCheckBox("提取几何搜索兜底")
        self.geometry_cb.setToolTip("批量提取失败时执行 ±5° 旋转 / 裁剪 / 留白 / 缩放恢复，耗时更长")
        for cb in (self.adaptive_cb, self.texture_vis_cb, self.frame_ecc_cb,
                   self.saturation_cb, self.highlight_cb, self.downscale_cb, self.geometry_cb):
            cb.toggled.connect(lambda _c: self._save_config())
        self.gen_adv_widget = QWidget()
        gen_adv_layout = QVBoxLayout(self.gen_adv_widget)
        gen_adv_layout.setContentsMargins(0, 0, 0, 0)
        gen_adv_layout.setSpacing(6)
        gen_adv_row1 = QHBoxLayout()
        gen_adv_row1.setSpacing(14)
        for cb in (self.adaptive_cb, self.texture_vis_cb):
            gen_adv_row1.addWidget(cb)
        self.frame_ecc_widget = QWidget()
        frame_ecc_layout = QHBoxLayout(self.frame_ecc_widget)
        frame_ecc_layout.setContentsMargins(0, 0, 0, 0)
        frame_ecc_layout.setSpacing(0)
        frame_ecc_layout.addWidget(self.frame_ecc_cb)
        gen_adv_row1.addWidget(self.frame_ecc_widget)
        gen_adv_row1.addStretch(1)
        gen_adv_layout.addLayout(gen_adv_row1)
        gen_adv_row2 = QHBoxLayout()
        gen_adv_row2.setSpacing(14)
        for cb in (self.saturation_cb, self.highlight_cb, self.downscale_cb):
            gen_adv_row2.addWidget(cb)
        gen_adv_row2.addStretch(1)
        gen_adv_layout.addLayout(gen_adv_row2)
        self.extract_adv_widget = QWidget()
        extract_adv_layout = QHBoxLayout(self.extract_adv_widget)
        extract_adv_layout.setContentsMargins(0, 0, 0, 0)
        extract_adv_layout.setSpacing(0)
        extract_adv_layout.addWidget(self.geometry_cb)
        extract_adv_layout.addStretch(1)
        row_opt.addWidget(self.gen_adv_widget)
        row_opt.addWidget(self.extract_adv_widget)
        row_opt.addStretch(1)
        cfg_card.body.addLayout(row_opt)

        row_resume = QHBoxLayout()
        row_resume.setSpacing(10)
        row_resume.addWidget(make_label("并发处理", "muted"))
        self.workers_spin = QSpinBox()
        self.workers_spin.setRange(1, 8)
        self.workers_spin.setValue(2)
        self.workers_spin.setToolTip("同时处理的文件数（1 为串行）")
        self.workers_spin.valueChanged.connect(lambda _v: self._save_config())
        row_resume.addWidget(self.workers_spin)
        self.resume_chk = QCheckBox("断点续跑")
        self.resume_chk.setChecked(True)
        self.resume_chk.setToolTip("任务被取消或中断后，以相同参数再次启动时自动跳过上次已成功的文件；全部完成或点击“清除断点”后清空记录")
        self.resume_chk.toggled.connect(lambda _c: self._save_config())
        row_resume.addWidget(self.resume_chk)
        self.clear_resume_btn = make_button("清除断点", "secondary", self._clear_resume_state)
        row_resume.addWidget(self.clear_resume_btn)
        row_resume.addStretch(1)
        cfg_card.body.addLayout(row_resume)

        self.output_dir = PathPicker(cfg_card, "输出目录（批量生成必填；提取结果只写入下方结果表）", mode="dir",
                                     on_change=lambda *_: self._save_config())
        cfg_card.body.addWidget(self.output_dir)

        self.extract_output_dir = PathPicker(
            cfg_card, "提取结果保存目录（自由水印图片/二进制/混合模式必填）", mode="dir",
            on_change=lambda *_: self._save_config())
        cfg_card.body.addWidget(self.extract_output_dir)

        self.template_widget = QWidget()
        row_tpl = QHBoxLayout(self.template_widget)
        row_tpl.setContentsMargins(0, 0, 0, 0)
        row_tpl.setSpacing(10)
        row_tpl.addWidget(make_label("载荷模板", "muted"))
        self.payload_entry = QLineEdit("QcoreScanKit-{name}-{index}")
        self.payload_entry.textChanged.connect(self._on_template_changed)
        row_tpl.addWidget(self.payload_entry, 1)
        cfg_card.body.addWidget(self.template_widget)

        self.gen_image_widget = QWidget()
        gen_image_layout = QVBoxLayout(self.gen_image_widget)
        gen_image_layout.setContentsMargins(0, 0, 0, 0)
        gen_image_layout.setSpacing(4)
        gen_image_layout.addWidget(make_label("水印图片（灰度 >128 记为 1，透明区域按白底；可拖拽图片到此处）", "section"))
        self.batch_wm_picker = PathPicker(
            self.gen_image_widget, "水印图片", mode="open",
            filetypes=[("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic"),
                       ("所有文件", "*")],
            on_change=lambda *_: self._on_batch_free_payload_changed(),
            placeholder="选择水印图片作为批量自由水印载荷，或直接拖拽图片到此处",
            accept_drops=True, drop_kind="image",
        )
        gen_image_layout.addWidget(self.batch_wm_picker)
        self.batch_wm_info_label = make_label("水印比特数 = 水印图片宽 × 高，必须严格小于每张载体图的 4×4 分块数。", "hint")
        self.batch_wm_info_label.setWordWrap(True)
        gen_image_layout.addWidget(self.batch_wm_info_label)
        cfg_card.body.addWidget(self.gen_image_widget)

        self.gen_binary_widget = QWidget()
        gen_binary_layout = QVBoxLayout(self.gen_binary_widget)
        gen_binary_layout.setContentsMargins(0, 0, 0, 0)
        gen_binary_layout.setSpacing(4)
        gen_binary_layout.addWidget(make_label("二进制数据文件（任意格式，按字节高位在前展开为 0/1 比特；可拖拽文件到此处）", "section"))
        self.batch_bin_picker = PathPicker(
            self.gen_binary_widget, "二进制数据文件", mode="open",
            filetypes=[("所有文件", "*")],
            on_change=lambda *_: self._on_batch_free_payload_changed(),
            placeholder="选择任意 .bin / .dat / 文档等二进制文件，或直接拖拽到此处",
            accept_drops=True, drop_kind="any",
        )
        gen_binary_layout.addWidget(self.batch_bin_picker)
        self.batch_bin_info_label = make_label("水印比特数 = 文件字节数 × 8，必须严格小于每张载体图的 4×4 分块数。", "hint")
        self.batch_bin_info_label.setWordWrap(True)
        gen_binary_layout.addWidget(self.batch_bin_info_label)
        cfg_card.body.addWidget(self.gen_binary_widget)

        self.extract_payload_widget = QWidget()
        extract_payload_layout = QVBoxLayout(self.extract_payload_widget)
        extract_payload_layout.setContentsMargins(0, 0, 0, 0)
        extract_payload_layout.setSpacing(4)
        extract_kind_row = QHBoxLayout()
        extract_kind_row.setSpacing(10)
        extract_kind_row.addWidget(make_label("提取类型", "muted"))
        self.extract_payload_kind = QComboBox()
        self.extract_payload_kind.addItems([
            "文本 / 元数据（固定帧，兼容扩展帧）",
            "水印图片（自由水印，按宽高还原灰度图）",
            "二进制文件（自由水印，按 bitCount 还原字节）",
            "混合模式（固定帧 → 水印图片 → 二进制）",
        ])
        self.extract_payload_kind.setMinimumWidth(330)
        self.extract_payload_kind.currentIndexChanged.connect(self._on_extract_payload_kind_changed)
        extract_kind_row.addWidget(self.extract_payload_kind, 1)
        extract_payload_layout.addLayout(extract_kind_row)
        self.extract_payload_hint_label = make_label(
            "按上方提取类型逐张处理；自由水印提取结果会自动保存到“提取结果保存目录”。", "hint")
        self.extract_payload_hint_label.setWordWrap(True)
        extract_payload_layout.addWidget(self.extract_payload_hint_label)
        cfg_card.body.addWidget(self.extract_payload_widget)

        self.extract_wm_widget = QWidget()
        extract_wm_row = QHBoxLayout(self.extract_wm_widget)
        extract_wm_row.setContentsMargins(0, 0, 0, 0)
        extract_wm_row.setSpacing(8)
        extract_wm_row.addWidget(make_label("水印图片宽", "muted"))
        self.extract_wm_w_spin = QSpinBox()
        self.extract_wm_w_spin.setRange(1, 16384)
        self.extract_wm_w_spin.setValue(16)
        self.extract_wm_w_spin.valueChanged.connect(lambda _v: self._save_config())
        extract_wm_row.addWidget(self.extract_wm_w_spin)
        extract_wm_row.addWidget(make_label("高", "muted"))
        self.extract_wm_h_spin = QSpinBox()
        self.extract_wm_h_spin.setRange(1, 16384)
        self.extract_wm_h_spin.setValue(16)
        self.extract_wm_h_spin.valueChanged.connect(lambda _v: self._save_config())
        extract_wm_row.addWidget(self.extract_wm_h_spin)
        extract_wm_row.addWidget(make_label("（还原灰度水印图）", "hint"))
        extract_wm_row.addStretch(1)
        cfg_card.body.addWidget(self.extract_wm_widget)

        self.extract_bits_widget = QWidget()
        extract_bits_row = QHBoxLayout(self.extract_bits_widget)
        extract_bits_row.setContentsMargins(0, 0, 0, 0)
        extract_bits_row.setSpacing(8)
        extract_bits_row.addWidget(make_label("bitCount", "muted"))
        self.extract_bits_spin = QSpinBox()
        self.extract_bits_spin.setRange(1, 2_000_000_000)
        self.extract_bits_spin.setValue(128)
        self.extract_bits_spin.valueChanged.connect(lambda _v: self._save_config())
        extract_bits_row.addWidget(self.extract_bits_spin)
        extract_bits_row.addWidget(make_label("（二进制字节数 × 8）", "hint"))
        extract_bits_row.addStretch(1)
        cfg_card.body.addWidget(self.extract_bits_widget)

        self.extract_strength_widget = QWidget()
        extract_strength_row = QHBoxLayout(self.extract_strength_widget)
        extract_strength_row.setContentsMargins(0, 0, 0, 0)
        extract_strength_row.setSpacing(8)
        extract_strength_row.addWidget(make_label("自由水印强度（需与生成时一致）", "muted"))
        self.extract_strength_spin = QSpinBox()
        self.extract_strength_spin.setRange(8, 64)
        self.extract_strength_spin.setValue(24)
        self.extract_strength_spin.valueChanged.connect(lambda _v: self._save_config())
        extract_strength_row.addWidget(self.extract_strength_spin)
        extract_strength_row.addWidget(make_label("（与生成页强度一一对应，映射 d1/d2）", "hint"))
        extract_strength_row.addStretch(1)
        cfg_card.body.addWidget(self.extract_strength_widget)

        self.gen_mode_row = QWidget()
        row3 = QHBoxLayout(self.gen_mode_row)
        row3.setContentsMargins(0, 0, 0, 0)
        row3.setSpacing(10)
        row3.addWidget(make_label("生成方式", "muted"))
        self.generate_mode = QComboBox()
        self.generate_mode.addItems(["在所选图片上嵌入水印（保留原图尺寸）", "按载体尺寸新建空白载体图"])
        self.generate_mode.setMinimumWidth(290)
        self.generate_mode.currentIndexChanged.connect(self._on_generate_mode_changed)
        row3.addWidget(self.generate_mode)
        self.size_widget = QWidget()
        size_layout = QHBoxLayout(self.size_widget)
        size_layout.setContentsMargins(0, 0, 0, 0)
        size_layout.setSpacing(8)
        size_layout.addSpacing(8)
        size_layout.addWidget(make_label("载体尺寸 宽", "muted"))
        self.gen_w = QSpinBox()
        self.gen_w.setRange(16, 20000)
        self.gen_w.setValue(600)
        self.gen_w.setSuffix(" px")
        self.gen_w.valueChanged.connect(self._on_batch_size_changed)
        size_layout.addWidget(self.gen_w)
        size_layout.addWidget(make_label("高", "muted"))
        self.gen_h = QSpinBox()
        self.gen_h.setRange(16, 20000)
        self.gen_h.setValue(600)
        self.gen_h.setSuffix(" px")
        self.gen_h.valueChanged.connect(self._on_batch_size_changed)
        size_layout.addWidget(self.gen_h)
        row3.addWidget(self.size_widget)
        row3.addStretch(1)
        cfg_card.body.addWidget(self.gen_mode_row)

        self.batch_hint_label = make_label("占位符：{name}=文件名（不含扩展名），{index}=序号（从 1 开始），{ext}=扩展名。\n"
                                           "批量生成输出路径：输出目录 / 所选目录名 / 子目录 / 文件名_watermarked.png（不覆盖源目录）。",
                                           "hint")
        self.batch_hint_label.setWordWrap(True)
        cfg_card.body.addWidget(self.batch_hint_label)

        act_row = QHBoxLayout()
        act_row.setSpacing(8)
        self.run_btn = make_button("开始批量处理", "primary", self._start)
        self.cancel_btn = make_button("取消", "secondary", self._cancel)
        set_active(self.cancel_btn, False)
        self.export_json_btn = make_button("导出 JSON…", "secondary", lambda: self._export("json"))
        self.export_csv_btn = make_button("导出 CSV…", "secondary", lambda: self._export("csv"))
        self.open_dir_btn = make_button("打开输出目录", "secondary", self._open_output_dir)
        for btn in (self.run_btn, self.cancel_btn, self.export_json_btn, self.export_csv_btn, self.open_dir_btn):
            act_row.addWidget(btn)
        self.progress = QProgressBar()
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        self.progress.setMinimumWidth(170)
        act_row.addWidget(self.progress, 1)
        cfg_card.body.addLayout(act_row)

        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        cfg_card.body.addWidget(self.error_label)
        self.progress_label = make_label("就绪", "muted")
        cfg_card.body.addWidget(self.progress_label)
        body.addWidget(cfg_card)

        # 结果
        res_card = Card("处理结果")
        res_tools = QHBoxLayout()
        res_tools.setSpacing(8)
        self.only_failed = QCheckBox("只看失败/跳过")
        self.only_failed.toggled.connect(self._on_only_failed_toggled)
        res_tools.addWidget(self.only_failed)
        self.only_success = QCheckBox("只看成功")
        self.only_success.toggled.connect(self._on_only_success_toggled)
        res_tools.addWidget(self.only_success)
        self.retry_btn = make_button("重试失败项", "secondary", self._retry_failed)
        res_tools.addWidget(self.retry_btn)
        self.save_all_images_btn = make_button("保存全部图片…", "secondary", self._save_all_images)
        set_active(self.save_all_images_btn, False)
        res_tools.addWidget(self.save_all_images_btn)
        res_tools.addStretch(1)
        self.result_count_label = make_label("共 0 项结果（成功 0 / 失败 0 / 跳过 0）", "muted")
        res_tools.addWidget(self.result_count_label)
        res_card.body.addLayout(res_tools)

        export_bar = QHBoxLayout()
        export_bar.setSpacing(8)
        export_bar.addWidget(make_label("导出文件：", "muted"))
        self.export_path_label = make_label("尚未导出", "muted")
        self.export_path_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        export_bar.addWidget(self.export_path_label, 1)
        self.open_export_btn = make_button("打开文件", "secondary", self._open_export_file)
        self.reveal_export_btn = make_button("打开所在目录", "secondary", self._reveal_export_file)
        set_active(self.open_export_btn, False)
        set_active(self.reveal_export_btn, False)
        export_bar.addWidget(self.open_export_btn)
        export_bar.addWidget(self.reveal_export_btn)
        res_card.body.addLayout(export_bar)

        split = QSplitter(Qt.Orientation.Horizontal)
        split.setMinimumHeight(360)
        self.result_tree = QTreeWidget()
        self.result_tree.setColumnCount(4)
        self.result_tree.setHeaderLabels(["文件", "状态", "识别/生成结果或错误", "输出文件"])
        self.result_tree.setRootIsDecorated(False)
        self.result_tree.setAlternatingRowColors(True)
        self.result_tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        make_columns_resizable(self.result_tree, [150, 76, 300, 260])
        self.result_tree.itemSelectionChanged.connect(self._on_result_select)
        self.result_tree.itemDoubleClicked.connect(self._on_result_double_click)
        split.addWidget(self.result_tree)

        detail = QWidget()
        detail_layout = QVBoxLayout(detail)
        detail_layout.setContentsMargins(10, 0, 0, 0)
        detail_layout.setSpacing(6)
        detail_bar = QHBoxLayout()
        detail_bar.addWidget(make_label("结果详情", "section"))
        detail_bar.addStretch(1)
        self.copy_result_btn = make_button("复制水印/载荷", "secondary", self._copy_selected_result)
        self.save_image_btn = make_button("保存图片…", "secondary", self._save_selected_image)
        self.open_result_btn = make_button("打开文件", "secondary", self._open_selected_file)
        set_active(self.copy_result_btn, False)
        set_active(self.save_image_btn, False)
        set_active(self.open_result_btn, False)
        detail_bar.addWidget(self.copy_result_btn)
        detail_bar.addWidget(self.save_image_btn)
        detail_bar.addWidget(self.open_result_btn)
        detail_layout.addLayout(detail_bar)
        self.result_preview = ImagePreview(detail, min_height=170)
        self.result_preview.setMaximumHeight(190)
        detail_layout.addWidget(self.result_preview)
        self.result_detail_text = make_text_edit("在左侧选择一条结果，可查看图片预览、完整水印文本或输出文件信息。", readonly=True)
        self.result_detail_text.setMinimumHeight(130)
        detail_layout.addWidget(self.result_detail_text, 1)
        split.addWidget(detail)
        split.setStretchFactor(0, 3)
        split.setStretchFactor(1, 2)
        res_card.body.addWidget(split)
        body.addWidget(res_card)

    # ------------------------------------------------------------------ 配置
    def _apply_config(self) -> None:
        self._applying_config = True
        try:
            if hasattr(self.config, "recent_dir"):
                recent = self.config.recent_dir("dir")
                if recent:
                    self._last_browse_dir = recent
            section = self.config.section("batch") or {}
            op = int(section.get("operation", 0))
            if 0 <= op <= 1:
                self.operation.setCurrentIndex(op)
            self.overwrite.setChecked(bool(section.get("overwrite", False)))
            self.resume_chk.setChecked(bool(section.get("resume", True)))
            try:
                self.workers_spin.setValue(max(1, min(8, int(section.get("workers", 2)))))
            except Exception:  # noqa: BLE001
                self.workers_spin.setValue(2)
            template = section.get("payload_template") or "QcoreScanKit-{name}-{index}"
            self.payload_entry.setText(str(template))
            kind = int(section.get("payload_kind", 0))
            if 0 <= kind <= 2:
                self.batch_payload_kind.setCurrentIndex(kind)
            self.batch_wm_picker.set(str(section.get("watermark_image", "") or ""), notify=False)
            self.batch_bin_picker.set(str(section.get("binary_payload", "") or ""), notify=False)
            algo = int(section.get("algorithm", 0))
            if 0 <= algo <= 2:
                self.algorithm.setCurrentIndex(algo)
            gen_mode = int(section.get("generate_mode", 0))
            if 0 <= gen_mode <= 1:
                self.generate_mode.setCurrentIndex(gen_mode)
            try:
                self.gen_w.setValue(int(str(section.get("width", "600"))))
                self.gen_h.setValue(int(str(section.get("height", "600"))))
                self.gen_strength.setValue(int(float(str(section.get("strength", "24")))))
            except Exception:  # noqa: BLE001
                pass
            extract_kind = int(section.get("extract_payload_kind", 0))
            if 0 <= extract_kind <= 3:
                self.extract_payload_kind.setCurrentIndex(extract_kind)
            try:
                self.extract_wm_w_spin.setValue(int(str(section.get("extract_wm_w", "16"))))
                self.extract_wm_h_spin.setValue(int(str(section.get("extract_wm_h", "16"))))
                self.extract_bits_spin.setValue(int(str(section.get("extract_bit_count", "128"))))
                self.extract_strength_spin.setValue(int(float(str(section.get("extract_strength", "24")))))
            except Exception:  # noqa: BLE001
                pass
            out_dir = str(section.get("output_dir", "") or self.config.get("default_output_dir", "") or "")
            self.output_dir.set(out_dir, notify=False)
            extract_out_dir = str(
                section.get("extract_output_dir", "") or out_dir
                or self.config.get("default_output_dir", "") or "")
            self.extract_output_dir.set(extract_out_dir, notify=False)
            self._update_batch_free_info()
        except Exception:  # noqa: BLE001
            pass
        finally:
            self._applying_config = False

    def on_settings_reset(self) -> None:
        self._apply_config()

    def _save_config(self, *_args) -> None:
        if self._applying_config:
            return
        section = self.config.section("batch") or {}
        section.update({
            "operation": int(self.operation.currentIndex()),
            "overwrite": bool(self.overwrite.isChecked()),
            "resume": bool(self.resume_chk.isChecked()),
            "workers": int(self.workers_spin.value()),
            "payload_template": self.payload_entry.text(),
            "payload_kind": int(self.batch_payload_kind.currentIndex()),
            "watermark_image": self.batch_wm_picker.get(),
            "binary_payload": self.batch_bin_picker.get(),
            "algorithm": int(self.algorithm.currentIndex()),
            "generate_mode": int(self.generate_mode.currentIndex()),
            "width": str(self.gen_w.value()),
            "height": str(self.gen_h.value()),
            "strength": str(self.gen_strength.value()),
            "output_dir": self.output_dir.get(),
            "extract_payload_kind": int(self.extract_payload_kind.currentIndex()),
            "extract_wm_w": int(self.extract_wm_w_spin.value()),
            "extract_wm_h": int(self.extract_wm_h_spin.value()),
            "extract_bit_count": int(self.extract_bits_spin.value()),
            "extract_strength": int(self.extract_strength_spin.value()),
            "extract_output_dir": self.extract_output_dir.get(),
        })
        self.config.set("batch", section)

    def on_close(self) -> None:
        self._save_config()

    # ------------------------------------------------------------------ 文件管理
    def _refresh_count(self) -> None:
        try:
            selected = len(self.file_tree.selectedItems())
        except Exception:  # noqa: BLE001
            selected = 0
        text = f"已添加 {len(self._files)} 个文件"
        if selected:
            text += f" · 已选 {selected} 项"
        self.count_label.setText(text)
        self.file_stack.setCurrentIndex(1 if self._files else 0)

    def _rebuild_file_tree(self) -> None:
        self.file_tree.clear()
        for resolved in self._files:
            rel = self._rel_paths.get(resolved, Path(resolved).name)
            QTreeWidgetItem([Path(resolved).name, resolved, rel])
            item = QTreeWidgetItem([Path(resolved).name, resolved, rel])
            item.setData(0, Qt.ItemDataRole.UserRole, resolved)
            self.file_tree.addTopLevelItem(item)
        self._refresh_count()

    def _on_header_clicked(self, column: int) -> None:
        self._sort_by({0: "name", 1: "path", 2: "rel"}.get(column, "name"))

    def _sort_by(self, column: str) -> None:
        if not self._files:
            return
        same = self._sort_state[0] == column
        reverse = (not self._sort_state[1]) if same else False
        self._sort_state = (column, reverse)

        def key(path: str):
            if column == "name":
                return Path(path).name.casefold()
            if column == "path":
                return path.casefold()
            return self._rel_paths.get(path, "").casefold()

        self._files.sort(key=key, reverse=reverse)
        self._rebuild_file_tree()

    def _set_error(self, message: str) -> None:
        self.error_label.setText(message or "")
        self.error_label.setVisible(bool(message))

    def _refresh_template_validation(self) -> None:
        try:
            self.payload_entry.text().format(name="sample", index=1, ext="png")
            if self.error_label.text().startswith("载荷模板"):
                self._set_error("")
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"载荷模板格式非法（仅支持 {{name}}/{{index}}/{{ext}}）：{exc}")

    def _on_template_changed(self, _text: str) -> None:
        self._refresh_template_validation()
        self._save_config()

    def _add_entries(self, entries: list[tuple[str, str]]) -> int:
        added_entries, added = merge_entries(self._rel_paths, entries)
        for resolved, rel_path in added_entries:
            self._files.append(resolved)
            item = QTreeWidgetItem([Path(resolved).name, resolved, rel_path])
            item.setData(0, Qt.ItemDataRole.UserRole, resolved)
            self.file_tree.addTopLevelItem(item)
        self._refresh_count()
        if added:
            self.log(f"批量列表新增 {added} 个文件，共 {len(self._files)} 个")
        return added

    def _add_paths(self, paths: Any, directory_root: Optional[str] = None) -> None:
        entries: list[tuple[str, str]] = []
        if directory_root:
            entries = directory_image_entries(directory_root, recursive=True)
        else:
            for p in paths:
                candidate = Path(p).expanduser()
                if candidate.is_file() and candidate.suffix.lower() in IMAGE_EXTS:
                    entries.append((str(candidate.resolve()), candidate.name))
        self._add_entries(entries)

    def on_drop_paths(self, paths: list[str]) -> bool:
        entries: list[tuple[str, str]] = []
        dir_count = 0
        for raw in paths or []:
            try:
                candidate = Path(str(raw)).expanduser()
            except OSError:
                continue
            if candidate.is_dir():
                dir_entries = directory_image_entries(candidate, recursive=True)
                if dir_entries:
                    entries.extend(dir_entries)
                    dir_count += 1
                    if hasattr(self.config, "push_recent_dir"):
                        self.config.push_recent_dir(str(candidate.resolve()), "dir")
            elif is_image_path(candidate) and candidate.is_file():
                entries.append((str(candidate.resolve()), candidate.name))
        added = self._add_entries(entries)
        if added:
            extra = f"（含 {dir_count} 个目录）" if dir_count else ""
            self.toast(f"已拖入添加 {added} 张图片{extra}", "success")
            self.log(f"拖入添加 {added} 张图片{extra}，当前共 {len(self._files)} 个文件")
            return True
        if paths:
            self.log("拖入的文件/目录中没有找到支持的图片")
            self.toast("拖入的内容中没有找到支持的图片文件", "warning")
        return False

    def _add_directory_recursive(self, directory: str) -> int:
        entries = directory_image_entries(directory, recursive=True)
        if not entries:
            self.log(f"目录（含子目录）下未找到支持的图片：{directory}")
            self.toast("所选目录（含子目录）下没有找到支持的图片文件", "warning")
            return 0
        self._last_browse_dir = str(Path(directory).expanduser().resolve())
        if hasattr(self.config, "push_recent_dir"):
            self.config.push_recent_dir(self._last_browse_dir, "dir")
        added = self._add_entries(entries)
        if added:
            self.toast(f"已递归添加 {added} 张图片", "success")
        return added

    def _choose_dir_or_images(self) -> None:
        chooser = ImageAndDirectoryChooser(self, self.theme, initial_dir=self._last_browse_dir)
        entries = chooser.show()
        self._last_browse_dir = str(chooser.current_dir)
        if entries:
            added = self._add_entries(entries)
            if added:
                self.toast(f"已添加 {added} 张图片", "success")
        else:
            self.toast("未选择任何图片", "info")

    def _add_files(self) -> None:
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("image") or self._last_browse_dir or ""
        paths, _ = QFileDialog.getOpenFileNames(
            self, "选择图片文件", initial or str(Path.home()),
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic);;所有文件 (*)")
        if paths:
            self._add_paths(paths)
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(paths[0]).parent, "image")

    def _add_dir(self) -> None:
        initial = self._last_browse_dir or (self.config.recent_dir("dir") if hasattr(self.config, "recent_dir") else "")
        directory = QFileDialog.getExistingDirectory(self, "选择目录（递归添加子目录内图片）", initial or str(Path.home()))
        if not directory:
            return
        added = self._add_directory_recursive(directory)
        if added:
            self.toast(f"已递归添加 {added} 张图片", "success")

    def _remove_selected(self) -> None:
        selected = self.file_tree.selectedItems()
        if not selected:
            self.toast("请先选中要移除的文件", "warning")
            return
        for item in selected:
            idx = self.file_tree.indexOfTopLevelItem(item)
            if idx >= 0:
                self.file_tree.takeTopLevelItem(idx)
        self._files = []
        for i in range(self.file_tree.topLevelItemCount()):
            item = self.file_tree.topLevelItem(i)
            if item is not None:
                self._files.append(str(item.data(0, Qt.ItemDataRole.UserRole)))
        keep = set(self._files)
        self._rel_paths = {path: rel for path, rel in self._rel_paths.items() if path in keep}
        self._refresh_count()
        self.log(f"已移除 {len(selected)} 个文件，剩余 {len(self._files)} 个")

    def _clear_files(self) -> None:
        if not self._files:
            return
        self.file_tree.clear()
        self._files.clear()
        self._rel_paths.clear()
        self._refresh_count()
        self.log("已清空待处理文件列表")

    # ------------------------------------------------------------------ 操作模式
    def _on_operation_changed(self, _index: int) -> None:
        self._sync_operation()
        self._save_config()

    def _batch_payload_kind(self) -> int:
        return int(self.batch_payload_kind.currentIndex())

    def _extract_payload_kind(self) -> int:
        return int(self.extract_payload_kind.currentIndex())

    def _sync_operation(self) -> None:
        generating = self.operation.currentIndex() == 1
        embed_source = self.generate_mode.currentIndex() == 0
        kind = self._batch_payload_kind()
        extract_kind = self._extract_payload_kind()
        set_active(self.gen_top_widget, generating)
        set_active(self.algorithm_widget, generating and kind == 0)
        set_active(self.gen_adv_widget, generating)
        set_active(self.frame_ecc_widget, generating and kind == 0)
        set_active(self.extract_adv_widget, not generating)
        set_active(self.gen_payload_widget, generating)
        set_active(self.template_widget, generating and kind == 0)
        set_active(self.gen_image_widget, generating and kind == 1)
        set_active(self.gen_binary_widget, generating and kind == 2)
        set_active(self.extract_payload_widget, not generating)
        set_active(self.extract_wm_widget, not generating and extract_kind in (1, 3))
        set_active(self.extract_bits_widget, not generating and extract_kind in (2, 3))
        set_active(self.extract_strength_widget, not generating and extract_kind != 0)
        set_active(self.extract_output_dir, not generating and extract_kind != 0)
        set_active(self.batch_hint_label, generating)
        set_active(self.output_dir, generating)
        set_active(self.gen_mode_row, generating)
        set_active(self.size_widget, generating and not embed_source)
        if not generating:
            if extract_kind == 0:
                self.extract_payload_hint_label.setText(
                    "固定帧/扩展帧文本/JSON 提取；如需提取水印图片或二进制自由水印，请选择对应提取类型或混合模式。")
            elif extract_kind == 1:
                self.extract_payload_hint_label.setText(
                    "按水印宽高逐张还原灰度水印图，并自动保存为 <源文件名>_extracted_wm.png 到提取结果保存目录。")
            elif extract_kind == 2:
                self.extract_payload_hint_label.setText(
                    "按 bitCount 逐张还原二进制并保存为 <源文件名>_extracted_payload.bin；bitCount = 字节数 × 8。")
            else:
                self.extract_payload_hint_label.setText(
                    "先尝试固定帧文本；失败后分别按水印宽高与 bitCount 尝试自由水印，"
                    "按置信度（≥0.62）选择命中类型并自动保存结果；需提供水印宽高与 bitCount 候选参数。")
        if kind == 0:
            self.batch_hint_label.setText(
                "占位符：{name}=文件名（不含扩展名），{index}=序号（从 1 开始），{ext}=扩展名。\n"
                "批量生成输出路径：输出目录 / 所选目录名 / 子目录 / 文件名_watermarked.png（不覆盖源目录）。")
        else:
            payload_name = "水印图片" if kind == 1 else "二进制文件"
            self.batch_hint_label.setText(
                f"自由水印批量生成：每张载体嵌入同一份{payload_name}（按灰度 >128 或原始字节展开比特）。"
                "逐张在所选图片上嵌入时会校验每张图片容量；新建空白载体时按上方尺寸校验容量。\n"
                "提取时请在“提取水印”页自由水印提取区填写水印图片宽高或 bitCount（生成结果摘要会记录）。\n"
                "批量生成输出路径：输出目录 / 所选目录名 / 子目录 / 文件名_watermarked.png（不覆盖源目录）。")

    def _on_batch_payload_kind_changed(self, _index: int) -> None:
        self._sync_operation()
        self._update_batch_free_info()
        self._save_config()

    def _on_extract_payload_kind_changed(self, _index: int) -> None:
        self._sync_operation()
        self._save_config()

    def _on_batch_size_changed(self, _value: int) -> None:
        self._update_batch_free_info()
        self._save_config()

    def _on_batch_free_payload_changed(self, *_args) -> None:
        self._update_batch_free_info()
        self._save_config()

    @staticmethod
    def _free_capacity_bits(width: int, height: int) -> int:
        """自由水印最多可嵌入的比特数（严格小于 4×4 分块数）。"""
        return max(blind._block_count_for_size(width, height) - 1, 0)  # noqa: SLF001

    def _update_batch_free_info(self) -> None:
        kind = self._batch_payload_kind()
        if kind == 1:
            self.batch_bin_picker.clear_error()
            path = self.batch_wm_picker.get()
            if not path:
                self.batch_wm_info_label.setText("水印比特数 = 水印图片宽 × 高，必须严格小于每张载体图的 4×4 分块数。")
                self.batch_wm_picker.clear_error()
                return
            try:
                with Image.open(path) as wm:
                    wm.load()
                    wm_w, wm_h = wm.size
                bits = int(wm_w * wm_h)
            except Exception as exc:  # noqa: BLE001
                self.batch_wm_info_label.setText(f"无法读取水印图片：{exc}")
                self.batch_wm_picker.set_error("无法读取水印图片，请检查文件格式")
                return
            self._update_batch_free_capacity_info(
                bits, self.batch_wm_picker, self.batch_wm_info_label,
                f"水印图片 {wm_w} × {wm_h} = {bits} 比特")
        elif kind == 2:
            self.batch_wm_picker.clear_error()
            path = self.batch_bin_picker.get()
            if not path:
                self.batch_bin_info_label.setText("水印比特数 = 文件字节数 × 8，必须严格小于每张载体图的 4×4 分块数。")
                self.batch_bin_picker.clear_error()
                return
            try:
                size = int(Path(path).expanduser().stat().st_size)
            except OSError as exc:
                self.batch_bin_info_label.setText(f"无法读取二进制文件：{exc}")
                self.batch_bin_picker.set_error("无法读取二进制文件")
                return
            if size <= 0:
                self.batch_bin_info_label.setText("二进制数据文件为空，无法作为水印载荷。")
                self.batch_bin_picker.set_error("二进制数据文件为空")
                return
            bits = size * 8
            self._update_batch_free_capacity_info(
                bits, self.batch_bin_picker, self.batch_bin_info_label,
                f"二进制文件 {size} 字节 = {bits} 比特")
        else:
            self.batch_wm_picker.clear_error()
            self.batch_bin_picker.clear_error()

    def _update_batch_free_capacity_info(self, bits: int, picker: PathPicker,
                                         label: QLabel, prefix: str) -> None:
        embed_source = self.generate_mode.currentIndex() == 0
        if embed_source:
            label.setText(f"{prefix}；逐张校验每张图片的 4×4 分块容量（必须严格小于分块数）。")
            picker.clear_error()
            return
        w, h = int(self.gen_w.value()), int(self.gen_h.value())
        capacity = self._free_capacity_bits(w, h)
        label.setText(f"{prefix}；当前新建载体 {w} × {h} 最多可嵌入 {capacity} 比特。")
        if bits > capacity:
            picker.set_error(f"超出当前载体容量：需要 {bits} 比特，最多 {capacity} 比特，请增大载体尺寸或减小水印载荷")
        else:
            picker.clear_error()

    def _on_generate_mode_changed(self, _index: int) -> None:
        self._sync_operation()
        self._update_batch_free_info()
        self._save_config()

    def _option_flags(self) -> dict[str, bool]:
        return {
            "adaptive_strength": bool(self.adaptive_cb.isChecked()),
            "texture_visibility": bool(self.texture_vis_cb.isChecked()),
            "frame_ecc": bool(self.frame_ecc_cb.isChecked()),
            "saturation_headroom": bool(self.saturation_cb.isChecked()),
            "highlight_headroom": bool(self.highlight_cb.isChecked()),
            "downscale_robust": bool(self.downscale_cb.isChecked()),
            "geometry_search": bool(self.geometry_cb.isChecked()),
        }

    # ------------------------------------------------------------------ 执行
    def _validate_generate(self) -> dict[str, Any]:
        kind = self._batch_payload_kind()
        embed_source = self.generate_mode.currentIndex() == 0
        w = h = 0
        if not embed_source:
            w, h = int(self.gen_w.value()), int(self.gen_h.value())
            if w <= 0 or h <= 0:
                raise ValueError("生成尺寸必须大于 0")
        strength = float(self.gen_strength.value())
        if not (8.0 <= strength <= 64.0):
            raise ValueError("强度需在 8..64 之间")
        out_dir = self.output_dir.get()
        if not out_dir:
            raise ValueError("请选择批量生成输出目录")
        cfg: dict[str, Any] = {
            "payload_kind": kind, "embed_source": embed_source, "w": w, "h": h,
            "strength": strength, "out_dir": out_dir, "template": "",
            "wm_path": "", "wm_size": (0, 0), "bin_path": "", "bin_size": 0,
            "payload_bits": 0, "payload_sha1": "",
        }
        if kind == 0:
            payload_template = self.payload_entry.text()
            try:
                payload_template.format(name="sample", index=1, ext="png")
            except Exception as exc:  # noqa: BLE001
                raise ValueError(f"载荷模板格式非法（仅支持 {{name}}/{{index}}/{{ext}}）：{exc}") from exc
            cfg["template"] = payload_template
        elif kind == 1:
            wm_path = self.batch_wm_picker.get()
            target = Path(wm_path).expanduser() if wm_path else None
            if target is None or not target.is_file():
                raise ValueError("请选择有效的水印图片")
            try:
                raw = target.read_bytes()
                with Image.open(target) as wm:
                    wm.load()
                    wm_w, wm_h = wm.size
            except Exception as exc:  # noqa: BLE001
                raise ValueError(f"水印图片读取失败：{exc}") from exc
            if wm_w <= 0 or wm_h <= 0:
                raise ValueError("水印图片尺寸无效")
            bits = int(wm_w * wm_h)
            cfg.update({
                "wm_path": str(target.resolve()), "wm_size": (int(wm_w), int(wm_h)),
                "payload_bits": bits, "payload_sha1": hashlib.sha1(raw).hexdigest(),
            })
            if not embed_source:
                capacity = self._free_capacity_bits(w, h)
                if bits > capacity:
                    raise ValueError(
                        f"水印图片需要 {bits} 比特，当前新建载体尺寸 {w}×{h} 最多可嵌入 {capacity} 比特"
                        "（必须严格小于 4×4 分块数），请增大载体尺寸或缩小水印图片")
        elif kind == 2:
            bin_path = self.batch_bin_picker.get()
            target = Path(bin_path).expanduser() if bin_path else None
            if target is None or not target.is_file():
                raise ValueError("请选择有效的二进制数据文件")
            try:
                raw = target.read_bytes()
            except OSError as exc:
                raise ValueError(f"二进制数据文件读取失败：{exc}") from exc
            if not raw:
                raise ValueError("二进制数据文件为空")
            bits = len(raw) * 8
            cfg.update({
                "bin_path": str(target.resolve()), "bin_data": raw, "bin_size": len(raw),
                "payload_bits": bits, "payload_sha1": hashlib.sha1(raw).hexdigest(),
            })
            if not embed_source:
                capacity = self._free_capacity_bits(w, h)
                if bits > capacity:
                    raise ValueError(
                        f"二进制文件需要 {bits} 比特，当前新建载体尺寸 {w}×{h} 最多可嵌入 {capacity} 比特"
                        "（必须严格小于 4×4 分块数），请增大载体尺寸或减小二进制文件")
        else:
            raise ValueError("不支持的水印载荷类型")
        Path(out_dir).expanduser().mkdir(parents=True, exist_ok=True)
        return cfg

    def _validate_extract(self) -> dict[str, Any]:
        kind = self._extract_payload_kind()
        cfg: dict[str, Any] = {
            "payload_kind": kind, "wm_w": 0, "wm_h": 0, "bit_count": 0,
            "strength": 24.0, "out_dir": "",
        }
        if kind in (1, 3):
            wm_w = int(self.extract_wm_w_spin.value())
            wm_h = int(self.extract_wm_h_spin.value())
            if wm_w <= 0 or wm_h <= 0:
                raise ValueError("水印图片宽高必须大于 0")
            cfg["wm_w"] = wm_w
            cfg["wm_h"] = wm_h
        if kind in (2, 3):
            bit_count = int(self.extract_bits_spin.value())
            if bit_count <= 0:
                raise ValueError("bitCount 必须大于 0")
            cfg["bit_count"] = bit_count
        if kind != 0:
            strength = float(self.extract_strength_spin.value())
            if not (8.0 <= strength <= 64.0):
                raise ValueError("自由水印强度需在 8..64 之间")
            out_dir = self.extract_output_dir.get().strip()
            if not out_dir:
                raise ValueError("请选择提取结果保存目录（水印图片/二进制自由水印提取需要保存结果）")
            Path(out_dir).expanduser().mkdir(parents=True, exist_ok=True)
            cfg["strength"] = strength
            cfg["out_dir"] = out_dir
        if kind == 3 and (cfg["wm_w"] <= 0 or cfg["wm_h"] <= 0 or cfg["bit_count"] <= 0):
            raise ValueError("混合模式需要同时提供水印图片宽高与 bitCount 候选参数")
        return cfg

    def primary_action(self) -> None:
        self._start()

    def _start(self) -> None:
        self._set_error("")
        if not self._files:
            self._set_error("请先添加待处理文件：点击“选择目录/图片…”或“添加目录…”")
            self.toast("请先添加待处理文件", "warning")
            return
        if self.app.busy:
            self.toast("已有任务正在运行，请等待完成或取消", "warning")
            return
        generating = self.operation.currentIndex() == 1
        extract_cfg: Optional[dict[str, Any]] = None
        try:
            gen_cfg = self._validate_generate() if generating else None
            if not generating:
                extract_cfg = self._validate_extract()
        except Exception as exc:  # noqa: BLE001
            self._set_error(str(exc))
            self.toast(f"参数错误：{exc}", "error")
            return
        self._save_config()
        files = list(self._files)
        rel_paths = {path: self._rel_paths.get(path, Path(path).name) for path in files}
        overwrite = bool(self.overwrite.isChecked())
        algo_mode = self.algorithm.currentIndex()
        option_flags = self._option_flags()
        self._results.clear()
        self._result_items = {}
        self.result_tree.clear()
        self._reset_export_state()
        self._clear_selected_detail()
        self.refresh_results_buttons()
        self._refresh_result_view()
        self.progress.setValue(0)
        self.progress_label.setText(f"开始处理 0/{len(files)}")
        self._set_error("")
        cancel_event = self.app.cancel_event
        cancel_event.clear()

        resume_enabled = bool(self.resume_chk.isChecked())
        try:
            workers = max(1, min(8, int(self.workers_spin.value())))
        except Exception:  # noqa: BLE001
            workers = 1
        signature_flags = option_flags if any(option_flags.values()) else None
        signature = self._resume_signature(generating, algo_mode, gen_cfg, signature_flags,
                                           extract_cfg=extract_cfg)
        resume_done = self._load_resume_state(signature) if resume_enabled else {}
        pending: list[tuple[int, str]] = []
        resumed_records: list[dict[str, Any]] = []
        for index, file_path in enumerate(files, start=1):
            saved = resume_done.get(str(Path(file_path).resolve()))
            if isinstance(saved, dict) and saved.get("status") == "成功":
                rec = dict(saved)
                rec.update({
                    "file": file_path, "name": Path(file_path).name,
                    "relative": rel_paths.get(file_path, Path(file_path).name),
                    "index": index, "status": "成功",
                    "summary": "断点续跑：上次已成功" + (f"（{saved.get('summary', '')}）" if saved.get("summary") else ""),
                })
                resumed_records.append(rec)
            else:
                pending.append((index, file_path))
        resumed_keys = {str(Path(rec["file"]).resolve()) for rec in resumed_records}
        for rec in resumed_records:
            self._append_result(rec)
        if not pending:
            self.progress.setValue(100)
            self.progress_label.setText(f"完成：全部 {len(files)} 项已在断点记录中，无需重新处理")
            self.log(f"批量任务断点续跑：{len(resumed_records)}/{len(files)} 项上次已成功，已跳过")
            self.toast(f"断点续跑：{len(resumed_records)} 项上次已成功，无需重新处理", "success")
            return

        free_blind_opts: Optional[BlindWatermarkOptions] = None
        free_extract_opts: Optional[BlindWatermarkOptions] = None

        def _build_free_options(strength: float) -> BlindWatermarkOptions:
            return BlindWatermarkOptions(
                d1=strength * 1.5, d2=strength * (5.0 / 6.0),
                password_image=1, password_watermark=1, fast_mode=False,
                luma_only=False,
                adaptive_strength=option_flags["adaptive_strength"],
                visibility_optimized=False,
                texture_visibility=option_flags["texture_visibility"],
                frame_ecc=False,
                saturation_headroom=option_flags["saturation_headroom"],
                highlight_headroom=option_flags["highlight_headroom"],
                downscale_robust=option_flags["downscale_robust"],
            )

        if generating and gen_cfg is not None and int(gen_cfg.get("payload_kind", 0)) != 0:
            free_blind_opts = _build_free_options(float(gen_cfg["strength"]))
        if not generating and extract_cfg is not None and int(extract_cfg.get("payload_kind", 0)) != 0:
            free_extract_opts = _build_free_options(float(extract_cfg["strength"]))

        def worker():
            total = len(files)
            completed = len(resumed_records)
            local_results: list[dict[str, Any]] = []
            scheduled_outputs: set[str] = set()
            lock = threading.Lock()
            state_done: dict[str, dict] = {
                k: v for k, v in resume_done.items()
                if isinstance(v, dict) and v.get("status") == "成功" and k in resumed_keys
            }

            def process_one(index: int, file_path: str) -> None:
                nonlocal completed
                if cancel_event.is_set():
                    return
                cancel_check = cancel_event.is_set
                rel_path = rel_paths.get(file_path, Path(file_path).name)
                started = time.perf_counter()
                record: dict[str, Any] = {
                    "file": file_path, "name": Path(file_path).name, "relative": rel_path,
                    "index": index, "status": "成功", "summary": "", "output": "", "error": "",
                    "action": "generate" if generating else "extract",
                    "extract_mode": int(extract_cfg.get("payload_kind", 0)) if (not generating and isinstance(extract_cfg, dict)) else 0,
                    "text": "", "payload": "", "payload_kind": 0,
                    "algorithm": None, "algorithm_name": "",
                    "extended": False, "confidence": 0.0, "frame_bits": 0, "block_count": 0,
                    "bit_count": 0, "binary_size": 0, "payload_hex": "",
                    "width": 0, "height": 0, "elapsed_ms": 0,
                }
                try:
                    if generating:
                        cfg = gen_cfg if isinstance(gen_cfg, dict) else {}
                        payload_kind = int(cfg.get("payload_kind", 0))
                        w = int(cfg.get("w", 0))
                        h = int(cfg.get("h", 0))
                        out_dir = str(cfg.get("out_dir", ""))
                        embed_source = bool(cfg.get("embed_source", True))
                        strength = float(cfg.get("strength", 24.0))
                        src = Path(file_path)
                        record["payload_kind"] = payload_kind
                        if payload_kind == 0:
                            payload_template = str(cfg.get("template", ""))
                            payload = payload_template.format(name=src.stem, index=index, ext=src.suffix.lstrip("."))
                            if algo_mode == 0:
                                algorithm = 1 if len(payload.encode("utf-8")) > watermark.MAX_PAYLOAD_BYTES else 0
                            elif algo_mode == 2:
                                algorithm = 1
                            else:
                                algorithm = 0
                            algorithm_name = "抗攻击盲水印" if algorithm == 1 else "标准 DCT"
                        else:
                            payload = ""
                            algorithm = 1
                            if payload_kind == 1:
                                wm_w, wm_h = cfg.get("wm_size", (0, 0))
                                payload = (f"水印图片 {wm_w}×{wm_h}（{int(cfg.get('payload_bits', 0))} 比特）"
                                           f"· {Path(str(cfg.get('wm_path', ''))).name}")
                                algorithm_name = "自由水印（水印图片）"
                            else:
                                payload = (f"二进制文件 {int(cfg.get('bin_size', 0))} 字节"
                                           f"（{int(cfg.get('payload_bits', 0))} 比特）"
                                           f"· {Path(str(cfg.get('bin_path', ''))).name}")
                                algorithm_name = "自由水印（二进制文件）"
                        rel_parent = Path(rel_path).parent
                        out_folder = (Path(out_dir).expanduser() / rel_parent
                                      if str(rel_parent) not in ("", ".") else Path(out_dir).expanduser())
                        out_path = out_folder / f"{src.stem}_watermarked.png"
                        with lock:
                            dedupe_index = 2
                            while str(out_path.resolve()) in scheduled_outputs:
                                out_path = out_folder / f"{src.stem}_watermarked_{dedupe_index}.png"
                                dedupe_index += 1
                            scheduled_outputs.add(str(out_path.resolve()))
                        if payload_kind == 0:
                            record["text"] = payload
                        record["payload"] = payload
                        record["algorithm"] = algorithm
                        record["algorithm_name"] = algorithm_name
                        if out_path.exists() and not overwrite:
                            record["status"] = "跳过"
                            record["summary"] = f"输出已存在且未启用覆盖：{out_path.name}"
                            record["output"] = str(out_path)
                        elif payload_kind == 0:
                            opts = WatermarkOptions(
                                strength=strength, algorithm=algorithm, luma_only=False,
                                adaptive_strength=option_flags["adaptive_strength"],
                                texture_visibility=option_flags["texture_visibility"],
                                frame_ecc=option_flags["frame_ecc"],
                                saturation_headroom=option_flags["saturation_headroom"],
                                highlight_headroom=option_flags["highlight_headroom"],
                                downscale_robust=option_flags["downscale_robust"],
                            )
                            if embed_source:
                                img = load_image(file_path)
                                if cancel_check():
                                    return
                                out_img = watermark.embed_image(img, payload, opts, cancel=cancel_check)
                            else:
                                out_img = watermark.create_carrier_image(payload, w, h, opts,
                                                                         cancel=cancel_check)
                            if cancel_check():
                                return
                        else:
                            payload_bits = int(cfg.get("payload_bits", 0))
                            if embed_source:
                                carrier = load_image(file_path)
                                if cancel_check():
                                    return
                                shape = getattr(carrier, "shape", None)
                                if shape is not None:
                                    carrier_h, carrier_w = int(shape[0]), int(shape[1])
                                else:
                                    carrier_w, carrier_h = carrier.size  # type: ignore[union-attr]
                                capacity = max(blind._block_count_for_size(carrier_w, carrier_h) - 1, 0)  # noqa: SLF001
                                if payload_bits > capacity:
                                    raise ValueError(
                                        f"自由水印载荷需要 {payload_bits} 比特，当前图片 {carrier_w}×{carrier_h} "
                                        f"最多可嵌入 {capacity} 比特（必须严格小于 4×4 分块数）")
                            else:
                                carrier = blind.create_blank_carrier_image(w, h)
                                if cancel_check():
                                    return
                            if payload_kind == 1:
                                with Image.open(str(cfg.get("wm_path", ""))) as wm:
                                    wm.load()
                                    if cancel_check():
                                        return
                                    out_img = blind.embed_watermark_image(carrier, wm, free_blind_opts)
                            else:
                                out_img = blind.embed_bytes(carrier, bytes(cfg.get("bin_data", b"")), free_blind_opts)
                            if cancel_check():
                                return
                        # 保存输出（跳过分支已提前设置 output；自由水印失败会在外层捕获）
                        if record["status"] == "成功" and not record["output"]:
                            out_w, out_h = out_img.size  # type: ignore[possibly-undefined]
                            record["width"] = int(out_w)
                            record["height"] = int(out_h)
                            saved = save_image_smart(out_img, str(out_path))
                            mode_text = "嵌入原图" if embed_source else "新建载体"
                            if payload_kind == 0:
                                record["summary"] = (f"载荷={payload!r} algorithm={algorithm} "
                                                     f"size={out_w}×{out_h} · {mode_text}")
                            else:
                                record["summary"] = (f"载荷={payload} algorithm={algorithm} "
                                                     f"size={out_w}×{out_h} · {mode_text}")
                            record["output"] = saved
                    else:
                        ecfg = extract_cfg if isinstance(extract_cfg, dict) else {"payload_kind": 0}
                        ekind = int(ecfg.get("payload_kind", 0))
                        record["payload_kind"] = 0
                        record["extract_mode"] = ekind
                        with Image.open(file_path) as img:
                            img.load()
                            if cancel_check():
                                return
                            width, height = img.size
                            record["width"] = int(width)
                            record["height"] = int(height)
                            capacity = max(blind._block_count_for_size(width, height) - 1, 0)  # noqa: SLF001

                            def reserve_out_path(suffix: str) -> Path:
                                rel_parent = Path(rel_path).parent
                                out_root = (Path(str(ecfg.get("out_dir", ""))).expanduser() / rel_parent
                                            if str(rel_parent) not in ("", ".") else Path(str(ecfg.get("out_dir", ""))).expanduser())
                                out_root.mkdir(parents=True, exist_ok=True)
                                base = out_root / f"{Path(file_path).stem}{suffix}"
                                with lock:
                                    candidate = base
                                    dedupe = 2
                                    while str(candidate.resolve()) in scheduled_outputs or candidate.exists():
                                        candidate = base.with_name(f"{base.stem}_{dedupe}{base.suffix}")
                                        dedupe += 1
                                    scheduled_outputs.add(str(candidate.resolve()))
                                return candidate

                            def apply_text_result(res) -> None:
                                record["summary"] = (f"text={res.text!r} algorithm={res.algorithm} "
                                                     f"extended={res.extended} confidence={res.confidence:.4f}")
                                record["text"] = res.text or ""
                                record["payload"] = res.text or ""
                                record["payload_kind"] = 0
                                record["algorithm"] = res.algorithm
                                record["algorithm_name"] = "标准 DCT" if int(res.algorithm) == 0 else "抗攻击盲水印"
                                record["extended"] = res.extended
                                record["confidence"] = res.confidence
                                record["frame_bits"] = int(getattr(res, "frame_bits", 0) or 0)
                                record["block_count"] = int(getattr(res, "block_count", 0) or 0)

                            def apply_image_result(raw, wm_w: int, wm_h: int) -> None:
                                gray = blind.clamp_pixel_c(np.asarray(raw.averages, dtype=np.float64) * 255.0)
                                restored = blind.create_gray_image(gray.reshape(wm_h, wm_w))
                                target = reserve_out_path("_extracted_wm.png")
                                saved = save_image_smart(restored, str(target))
                                bits = int(wm_w * wm_h)
                                record["payload_kind"] = 1
                                record["bit_count"] = bits
                                record["text"] = ""
                                record["payload"] = f"水印图片 {wm_w}×{wm_h}（{bits} 比特）"
                                record["algorithm"] = 1
                                record["algorithm_name"] = "自由水印（水印图片）"
                                record["confidence"] = float(raw.confidence)
                                record["block_count"] = int(getattr(raw, "block_count", 0) or 0)
                                record["summary"] = (f"水印图片 {wm_w}×{wm_h}（{bits} 比特） "
                                                     f"confidence={float(raw.confidence):.4f}")
                                record["output"] = saved

                            def apply_binary_result(raw, bit_count: int) -> None:
                                data = blind.raw_bytes_from_bits(raw.bits, bit_count)
                                target = reserve_out_path("_extracted_payload.bin")
                                target.write_bytes(data)
                                preview = data.hex() if len(data) <= 64 else data[:64].hex() + "…"
                                hex_text = data.hex() if len(data) <= 2048 else data[:2048].hex() + "…"
                                record["payload_kind"] = 2
                                record["bit_count"] = bit_count
                                record["binary_size"] = len(data)
                                record["payload_hex"] = preview
                                record["text"] = ""
                                record["payload"] = hex_text
                                record["algorithm"] = 1
                                record["algorithm_name"] = "自由水印（二进制文件）"
                                record["confidence"] = float(raw.confidence)
                                record["block_count"] = int(getattr(raw, "block_count", 0) or 0)
                                record["summary"] = (f"二进制文件 {len(data)} 字节（{bit_count} 比特） "
                                                     f"confidence={float(raw.confidence):.4f} hex={preview}")
                                record["output"] = str(target)

                            if ekind == 0:
                                res = watermark.extract(
                                    img, error_on_failure=True,
                                    geometry_search=option_flags["geometry_search"],
                                    cancel=cancel_check)
                                if cancel_check():
                                    return
                                if res is None:
                                    record["status"] = "失败"
                                    record["summary"] = "未检测到水印"
                                    record["error"] = "未检测到水印"
                                else:
                                    apply_text_result(res)
                            elif ekind == 1:
                                wm_w = int(ecfg.get("wm_w", 0))
                                wm_h = int(ecfg.get("wm_h", 0))
                                bits = wm_w * wm_h
                                if wm_w <= 0 or wm_h <= 0:
                                    raise ValueError("水印图片宽高必须大于 0")
                                if bits > capacity:
                                    raise ValueError(
                                        f"水印图片 {wm_w}×{wm_h} 需要 {bits} 比特，当前图片 {width}×{height} "
                                        f"最多可嵌入 {capacity} 比特")
                                raw = blind.extract_raw_result(img, bits, free_extract_opts)
                                if cancel_check():
                                    return
                                apply_image_result(raw, wm_w, wm_h)
                            elif ekind == 2:
                                bits = int(ecfg.get("bit_count", 0))
                                if bits <= 0:
                                    raise ValueError("bitCount 必须大于 0")
                                if bits > capacity:
                                    raise ValueError(
                                        f"bitCount={bits} 超过当前图片 {width}×{height} 的容量上限 {capacity}")
                                raw = blind.extract_raw_result(img, bits, free_extract_opts)
                                if cancel_check():
                                    return
                                apply_binary_result(raw, bits)
                            else:
                                text_res = None
                                try:
                                    text_res = watermark.extract(
                                        img, error_on_failure=True,
                                        geometry_search=option_flags["geometry_search"],
                                        cancel=cancel_check)
                                except Exception:  # noqa: BLE001
                                    if cancel_check():
                                        return
                                    text_res = None
                                if cancel_check():
                                    return
                                if text_res is not None:
                                    apply_text_result(text_res)
                                else:
                                    wm_w = int(ecfg.get("wm_w", 0))
                                    wm_h = int(ecfg.get("wm_h", 0))
                                    bits_cfg = int(ecfg.get("bit_count", 0))
                                    candidates: list[tuple[float, int, Any, int]] = []
                                    if wm_w > 0 and wm_h > 0:
                                        bits_img = wm_w * wm_h
                                        if bits_img <= capacity:
                                            raw_img = None
                                            try:
                                                raw_img = blind.extract_raw_result(img, bits_img, free_extract_opts)
                                            except Exception:  # noqa: BLE001
                                                if cancel_check():
                                                    return
                                            if (raw_img is not None
                                                    and float(raw_img.confidence) >= self.MIXED_FREE_MIN_CONFIDENCE):
                                                candidates.append((float(raw_img.confidence), 0, raw_img, bits_img))
                                    if bits_cfg > 0 and bits_cfg <= capacity:
                                        raw_bin = None
                                        try:
                                            raw_bin = blind.extract_raw_result(img, bits_cfg, free_extract_opts)
                                        except Exception:  # noqa: BLE001
                                            if cancel_check():
                                                return
                                        if (raw_bin is not None
                                                and float(raw_bin.confidence) >= self.MIXED_FREE_MIN_CONFIDENCE):
                                            candidates.append((float(raw_bin.confidence), 1, raw_bin, bits_cfg))
                                    if cancel_check():
                                        return
                                    if not candidates:
                                        raise ValueError(
                                            "混合模式未识别到有效水印（已尝试固定帧、水印图片与二进制候选参数）")
                                    candidates.sort(key=lambda item: (-item[0], item[1]))
                                    _conf, cand_kind, raw, bits = candidates[0]
                                    if cand_kind == 0:
                                        apply_image_result(raw, wm_w, wm_h)
                                    else:
                                        apply_binary_result(raw, bits)
                except Exception as exc:  # noqa: BLE001
                    if cancel_check() or getattr(exc, "code", None) == ERR_CANCELLED:
                        return
                    record["status"] = "失败"
                    record["summary"] = getattr(exc, "message", str(exc))
                    record["error"] = str(exc)
                if cancel_check():
                    return
                record["elapsed_ms"] = int((time.perf_counter() - started) * 1000)
                with lock:
                    completed += 1
                    cur_completed = completed
                    local_results.append(record)
                    if record["status"] == "成功":
                        state_done[str(Path(file_path).resolve())] = record
                        self._write_resume_state(signature, dict(state_done))
                self.app.post(lambda rec=record: self._append_result(rec))
                fraction = cur_completed / total if total else 1.0
                self.app.post_progress(fraction, f"处理中 {cur_completed}/{total}：{Path(file_path).name}")
                self.app.post(lambda c=cur_completed, t=total, n=Path(file_path).name:
                              self._set_local_progress(c, t, n))

            if workers <= 1:
                for index, file_path in pending:
                    if cancel_event.is_set():
                        break
                    process_one(index, file_path)
            else:
                with ThreadPoolExecutor(max_workers=workers, thread_name_prefix="qcore-batch") as pool:
                    futures: set = set()
                    iterator = iter(pending)

                    def fill() -> None:
                        while len(futures) < workers and not cancel_event.is_set():
                            try:
                                nxt = next(iterator)
                            except StopIteration:
                                break
                            futures.add(pool.submit(process_one, *nxt))

                    fill()
                    while futures:
                        done_set, _ = wait(futures, return_when=FIRST_COMPLETED)
                        futures -= done_set
                        for fut in done_set:
                            try:
                                fut.result()
                            except Exception as exc:  # noqa: BLE001
                                self.log(f"批量并发任务异常：{exc}")
                        fill()
            if not cancel_event.is_set():
                try:
                    state_path = self._resume_state_path()
                    if state_path.is_file():
                        state_path.unlink()
                except Exception:  # noqa: BLE001
                    pass
            return {"completed": completed, "total": total, "cancelled": cancel_event.is_set(),
                    "results": local_results}

        set_active(self.run_btn, False)
        set_active(self.cancel_btn, True)
        self.run_task("批量处理", worker, on_success=self._on_done,
                      on_error=self._on_error, cancelable=True)

    # ------------------------------------------------------------------ 断点续跑
    def _resume_state_path(self) -> Path:
        return Path(self.config.path).parent / "batch_resume.json"

    def _resume_signature(self, generating: bool, algo_mode: int, gen_cfg: Any,
                          option_flags: Optional[dict[str, bool]] = None,
                          extract_cfg: Optional[dict[str, Any]] = None) -> str:
        flags = dict(option_flags or {})
        if generating and gen_cfg is not None:
            if isinstance(gen_cfg, dict):
                kind = int(gen_cfg.get("payload_kind", 0))
                w = int(gen_cfg.get("w", 0))
                h = int(gen_cfg.get("h", 0))
                strength = float(gen_cfg.get("strength", 24.0))
                out_dir = str(gen_cfg.get("out_dir", ""))
                embed_source = bool(gen_cfg.get("embed_source", True))
                if kind == 0:
                    data = {
                        "op": "generate", "algo": int(algo_mode),
                        "template": str(gen_cfg.get("template", "")),
                        "w": w, "h": h, "strength": strength,
                        "out_dir": str(Path(out_dir).expanduser().resolve()),
                        "embed": embed_source,
                    }
                else:
                    data = {
                        "op": "generate", "algo": int(algo_mode),
                        "payload_kind": kind, "w": w, "h": h, "strength": strength,
                        "out_dir": str(Path(out_dir).expanduser().resolve()),
                        "embed": embed_source,
                        "payload_sha1": str(gen_cfg.get("payload_sha1", "")),
                    }
                    if kind == 1:
                        data["wm_path"] = str(gen_cfg.get("wm_path", ""))
                        data["wm_size"] = [int(v) for v in gen_cfg.get("wm_size", (0, 0))]
                    else:
                        data["bin_path"] = str(gen_cfg.get("bin_path", ""))
                        data["bin_size"] = int(gen_cfg.get("bin_size", 0))
            else:
                payload_template, w, h, strength, out_dir, embed_source = gen_cfg
                data = {
                    "op": "generate", "algo": int(algo_mode), "template": payload_template,
                    "w": int(w), "h": int(h), "strength": float(strength),
                    "out_dir": str(Path(out_dir).expanduser().resolve()), "embed": bool(embed_source),
                }
        else:
            if isinstance(extract_cfg, dict) and int(extract_cfg.get("payload_kind", 0)) != 0:
                data = {
                    "op": "extract", "payload_kind": int(extract_cfg.get("payload_kind", 0)),
                    "wm_w": int(extract_cfg.get("wm_w", 0)),
                    "wm_h": int(extract_cfg.get("wm_h", 0)),
                    "bit_count": int(extract_cfg.get("bit_count", 0)),
                    "strength": float(extract_cfg.get("strength", 24.0)),
                    "out_dir": str(Path(str(extract_cfg.get("out_dir", ""))).expanduser().resolve()),
                }
            else:
                data = {"op": "extract"}
        if flags:
            data["options"] = flags
        return hashlib.sha1(json.dumps(data, ensure_ascii=False, sort_keys=True).encode("utf-8")).hexdigest()

    def _load_resume_state(self, signature: str) -> dict[str, dict]:
        try:
            path = self._resume_state_path()
            if path.is_file():
                raw = json.loads(path.read_text(encoding="utf-8"))
                if raw.get("signature") == signature and isinstance(raw.get("completed"), dict):
                    return dict(raw["completed"])
        except Exception:  # noqa: BLE001
            pass
        return {}

    def _write_resume_state(self, signature: str, completed: dict[str, dict]) -> None:
        try:
            path = self._resume_state_path()
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps({"signature": signature, "completed": completed},
                                      ensure_ascii=False), encoding="utf-8")
            tmp.replace(path)
        except Exception:  # noqa: BLE001
            pass

    def _clear_resume_state(self) -> None:
        try:
            path = self._resume_state_path()
            if path.is_file():
                path.unlink()
                self.toast("已清除断点续跑记录", "success")
            else:
                self.toast("没有可清除的断点记录", "info")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"清除断点记录失败：{exc}", "error")

    def _set_local_progress(self, completed: int, total: int, name: str) -> None:
        self.progress.setValue(int(completed / total * 100) if total else 100)
        self.progress_label.setText(f"处理中 {completed}/{total}：{name}")

    def _cancel(self) -> None:
        self.progress_label.setText("正在取消…")
        set_active(self.cancel_btn, False)
        self.app.cancel_current()

    # ------------------------------------------------------------------ 结果
    def _on_only_failed_toggled(self, checked: bool) -> None:
        if checked and self.only_success.isChecked():
            self.only_success.blockSignals(True)
            self.only_success.setChecked(False)
            self.only_success.blockSignals(False)
        self._refresh_result_view()

    def _on_only_success_toggled(self, checked: bool) -> None:
        if checked and self.only_failed.isChecked():
            self.only_failed.blockSignals(True)
            self.only_failed.setChecked(False)
            self.only_failed.blockSignals(False)
        self._refresh_result_view()

    def _passes_result_filter(self, record: dict) -> bool:
        status = record.get("status", "成功")
        if self.only_failed.isChecked():
            return status != "成功"
        if self.only_success.isChecked():
            return status == "成功"
        return True

    def _insert_result_row(self, record: dict) -> QTreeWidgetItem:
        item = QTreeWidgetItem([
            record.get("name", ""), record.get("status", "成功"),
            record.get("summary", ""), record.get("output", ""),
        ])
        item.setData(0, Qt.ItemDataRole.UserRole, record)
        item.setToolTip(2, str(record.get("summary", "")))
        item.setToolTip(3, str(record.get("output", "")))
        self.result_tree.addTopLevelItem(item)
        self._result_items[id(item)] = record
        self._gallery_cache = None
        return item

    def _append_result(self, record: dict) -> None:
        self._results.append(record)
        if self._passes_result_filter(record):
            item = self._insert_result_row(record)
            self.result_tree.scrollToItem(item)
        self._set_result_count()
        self.refresh_results_buttons()

    def _set_result_count(self) -> None:
        stats = {"成功": 0, "失败": 0, "跳过": 0}
        for rec in self._results:
            status = rec.get("status", "成功")
            stats[status] = stats.get(status, 0) + 1
        self.result_count_label.setText(
            f"共 {len(self._results)} 项结果（成功 {stats.get('成功', 0)} / 失败 {stats.get('失败', 0)} / 跳过 {stats.get('跳过', 0)}）"
        )

    def refresh_results_buttons(self) -> None:
        has_results = bool(self._results)
        set_active(self.export_json_btn, has_results)
        set_active(self.export_csv_btn, has_results)
        set_active(self.save_all_images_btn, has_results)

    def _refresh_result_view(self) -> None:
        selected = self._selected_result_record()
        selected_file = selected.get("file") if selected else None
        self.result_tree.clear()
        self._result_items = {}
        self._gallery_cache = None
        for rec in self._results:
            if self._passes_result_filter(rec):
                self._insert_result_row(rec)
        self._set_result_count()
        self.refresh_results_buttons()
        if selected_file:
            for i in range(self.result_tree.topLevelItemCount()):
                item = self.result_tree.topLevelItem(i)
                rec = item.data(0, Qt.ItemDataRole.UserRole) if item else None
                if rec and rec.get("file") == selected_file:
                    self.result_tree.setCurrentItem(item)
                    self._on_result_select()
                    return
        if self.result_tree.topLevelItemCount() > 0:
            first = self.result_tree.topLevelItem(0)
            self.result_tree.setCurrentItem(first)
            self._on_result_select()
        else:
            self._clear_selected_detail()

    def _selected_result_record(self) -> Optional[dict]:
        item = self.result_tree.currentItem()
        if item is None:
            selected = self.result_tree.selectedItems()
            item = selected[0] if selected else None
        if item is None:
            return None
        rec = item.data(0, Qt.ItemDataRole.UserRole)
        return rec if isinstance(rec, dict) else None

    def _set_detail_text(self, text: str) -> None:
        self.result_detail_text.setPlainText(text or "")

    def _clear_selected_detail(self) -> None:
        self._set_detail_text("在左侧选择一条结果，可查看图片预览、完整水印文本或输出文件信息。")
        self.result_preview.clear("暂无图片预览\n选中结果可查看原图或生成结果")
        set_active(self.copy_result_btn, False)
        set_active(self.save_image_btn, False)
        set_active(self.open_result_btn, False)

    def _preview_target(self, record: dict) -> Optional[Path]:
        output = str(record.get("output") or "")
        source = str(record.get("file") or "")
        if output:
            output_path = Path(output)
            if output_path.is_file() and output_path.suffix.lower() in IMAGE_EXTS:
                return output_path
        return Path(source) if source and Path(source).is_file() else None

    def _visible_result_records(self) -> list[tuple[QTreeWidgetItem, dict]]:
        records: list[tuple[QTreeWidgetItem, dict]] = []
        for i in range(self.result_tree.topLevelItemCount()):
            item = self.result_tree.topLevelItem(i)
            if item is None:
                continue
            rec = self._result_items.get(id(item))
            if not isinstance(rec, dict):
                rec = item.data(0, Qt.ItemDataRole.UserRole)
            if isinstance(rec, dict):
                records.append((item, rec))
        return records

    def _select_result_record(self, record: dict) -> None:
        for item, rec in self._visible_result_records():
            if rec is record:
                self.result_tree.setCurrentItem(item)
                self.result_tree.scrollToItem(item)
                self._on_result_select()
                return

    def _result_gallery(self) -> list[tuple[Path, dict, QTreeWidgetItem]]:
        if self._gallery_cache is None:
            gallery: list[tuple[Path, dict, QTreeWidgetItem]] = []
            for item, rec in self._visible_result_records():
                path = self._preview_target(rec)
                if path is not None:
                    gallery.append((path, rec, item))
            self._gallery_cache = gallery
        return self._gallery_cache

    def _update_result_preview(self, record: dict) -> None:
        target = self._preview_target(record)
        if target is None:
            self.result_preview.clear("对应图片不存在")
            return
        try:
            self.result_preview.set_image(target)
        except Exception as exc:  # noqa: BLE001
            self.result_preview.clear(f"预览失败：{exc}")
            return
        gallery = self._result_gallery()
        images = [path for path, _rec, _item in gallery]
        titles = [
            f"{rec.get('name') or Path(str(rec.get('file', ''))).name} · {rec.get('status', '成功')}"
            for _path, rec, _item in gallery
        ]
        current_item = self.result_tree.currentItem()
        current = next((i for i, (_path, _rec, item) in enumerate(gallery) if item is current_item), 0)
        self.result_preview.set_gallery(
            images, current, titles,
            lambda idx: self._select_result_record(gallery[idx][1]) if 0 <= idx < len(gallery) else None,
            provider=self._viewer_gallery_data,
        )

    def _viewer_gallery_data(self) -> tuple[list[Path], int, list[str], Any]:
        """大图查看器实时取数：批量任务追加结果时同步图片列表与标题。"""
        self._gallery_cache = None
        gallery = self._result_gallery()
        images = [path for path, _rec, _item in gallery]
        titles = [
            f"{rec.get('name') or Path(str(rec.get('file', ''))).name} · {rec.get('status', '成功')}"
            for _path, rec, _item in gallery
        ]
        current_item = self.result_tree.currentItem()
        current = next((i for i, (_path, _rec, item) in enumerate(gallery) if item is current_item), 0)

        def on_change(idx: int) -> None:
            self._gallery_cache = None
            fresh = self._result_gallery()
            if 0 <= idx < len(fresh):
                self._select_result_record(fresh[idx][1])

        return images, current, titles, on_change

    def _on_result_select(self, *_args) -> None:
        record = self._selected_result_record()
        if not record:
            self._clear_selected_detail()
            return
        self._update_result_preview(record)
        status = str(record.get("status", "成功"))
        output = str(record.get("output") or "")
        lines: list[str] = []
        action = str(record.get("action") or ("extract" if not str(record.get("algorithm_name") or "").startswith("自由水印") and not output else "generate"))
        payload_kind = int(record.get("payload_kind", 0) or 0)
        if output and action == "extract":
            kind_label = {0: "文本/元数据", 1: "水印图片", 2: "二进制文件"}.get(payload_kind, "未知")
            lines.append(f"提取类型：{kind_label}")
            if payload_kind == 2:
                lines.append(f"二进制大小：{int(record.get('binary_size', 0) or 0)} 字节 · "
                             f"bitCount={int(record.get('bit_count', 0) or 0)}")
                preview_hex = str(record.get("payload_hex") or record.get("payload") or "")
                lines.append(f"HEX（前 64 字节）：{preview_hex}")
            else:
                lines.append(f"提取载荷：{record.get('payload') or record.get('text') or ''}")
                if record.get("bit_count"):
                    lines.append(f"bitCount：{record.get('bit_count')}")
            lines.append(f"输出文件：{output}")
            lines.append(f"源文件：{record.get('file', '')}")
            lines.append(f"算法/类型：{record.get('algorithm_name', '')}"
                         + (f"（algorithm={record.get('algorithm')}）" if record.get("algorithm") is not None else ""))
            lines.append(f"置信度：{float(record.get('confidence', 0.0) or 0.0):.4f}")
        elif output:
            lines.append(f"生成载荷：{record.get('text') or record.get('payload') or ''}")
            lines.append(f"输出文件：{output}")
            lines.append(f"源文件：{record.get('file', '')}")
            lines.append(f"算法：{record.get('algorithm_name', '')}"
                         + (f"（algorithm={record.get('algorithm')}）" if record.get("algorithm") is not None else ""))
        elif record.get("text"):
            lines.append(f"水印文本：{record['text']}")
            lines.append(f"源文件：{record.get('file', '')}")
            if record.get("algorithm") is not None:
                lines.append(f"算法：{record.get('algorithm_name', '')}（algorithm={record.get('algorithm')}）")
            lines.append(f"置信度：{float(record.get('confidence', 0.0) or 0.0):.4f} · "
                         f"扩展帧：{'是' if record.get('extended') else '否'}")
        else:
            lines.append(f"源文件：{record.get('file', '')}")
        if record.get("width") and record.get("height"):
            lines.append(f"图片尺寸：{record.get('width')} × {record.get('height')} 像素")
        if status != "成功":
            lines.append(f"状态：{status}")
            message = record.get("error") or record.get("summary") or "未知错误"
            lines.append(f"错误：{message}")
        elif record.get("relative") and output:
            lines.append(f"相对路径：{record.get('relative')}")
        if record.get("elapsed_ms"):
            lines.append(f"耗时：{record.get('elapsed_ms')} ms")
        self._set_detail_text("\n".join(lines))
        can_copy = bool(record.get("text") or record.get("summary"))
        path_exists = any(p and Path(str(p)).is_file() for p in (record.get("output"), record.get("file")))
        set_active(self.copy_result_btn, can_copy)
        set_active(self.save_image_btn, path_exists)
        set_active(self.open_result_btn, path_exists)

    def _copy_selected_result(self) -> None:
        record = self._selected_result_record()
        if not record:
            self.toast("请先选择一条处理结果", "warning")
            return
        if str(record.get("action") or "") == "extract" and int(record.get("payload_kind", 0) or 0) == 2:
            value = str(record.get("payload") or record.get("payload_hex") or record.get("summary") or "")
            label = "二进制 HEX"
        elif record.get("text"):
            value = str(record.get("text"))
            label = "水印载荷" if record.get("output") else "水印文本"
        elif str(record.get("action") or "") == "extract" and record.get("payload"):
            value = str(record.get("payload"))
            label = "提取载荷"
        elif record.get("summary"):
            value = str(record.get("summary"))
            label = "结果摘要"
        else:
            self.toast("当前结果没有可复制内容", "warning")
            return
        copy_to_clipboard(self, value)
        self.toast(f"已复制{label}（{len(value)} 字符）", "success")

    def _save_selected_image(self) -> None:
        record = self._selected_result_record()
        if not record:
            self.toast("请先选择一条处理结果", "warning")
            return
        source = self._preview_target(record)
        if source is None or not source.is_file():
            self.toast("当前结果没有可保存的图片", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("image_save") or ""
        if not initial_dir:
            initial_dir = self.output_dir.get() or str(self.config.get("default_output_dir", "") or "")
        if not initial_dir:
            initial_dir = str(source.parent)
        default_name = source.name
        path, _ = QFileDialog.getSaveFileName(
            self, "保存处理图片", str(Path(initial_dir) / default_name),
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff);;所有文件 (*)")
        if not path:
            return
        try:
            saved = save_image_to_path(source, path)
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(saved).parent, "image_save")
            self.log(f"批量处理图片已保存：{saved}")
            self.toast(f"图片已保存：{Path(saved).name}", "success")
        except Exception as exc:  # noqa: BLE001
            self.log(f"保存批量处理图片失败：{exc}")
            self.toast(f"保存失败：{exc}", "error")

    def _save_all_images(self) -> None:
        targets: list[tuple[Path, dict]] = []
        for record in self._results:
            if record.get("status") == "失败":
                continue
            source = self._preview_target(record)
            if source is not None and source.is_file():
                targets.append((source, record))
        if not targets:
            self.toast("当前没有可保存的处理图片", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("image_save") or ""
        if not initial_dir:
            initial_dir = self.output_dir.get() or str(self.config.get("default_output_dir", "") or "")
        folder = QFileDialog.getExistingDirectory(self, "选择图片保存目录", initial_dir or str(Path.home()))
        if not folder:
            return
        out_dir = Path(folder).expanduser()
        saved_count = 0
        failed: list[str] = []
        used: set[str] = set()
        for source, record in targets:
            rel_text = str(record.get("relative") or source.name)
            rel_path = Path(rel_text)
            if not rel_path.name:
                rel_path = Path(source.name)
            out_name = source.name if record.get("output") else rel_path.name
            dest = out_dir / rel_path.parent / out_name
            candidate = dest
            dedupe = 2
            while str(candidate.resolve()) in used or (candidate.exists() and candidate.resolve() != source.resolve()):
                candidate = dest.with_name(f"{dest.stem}_{dedupe}{dest.suffix}")
                dedupe += 1
            used.add(str(candidate.resolve()))
            try:
                save_image_to_path(source, candidate)
                saved_count += 1
            except Exception as exc:  # noqa: BLE001
                failed.append(f"{source.name}: {exc}")
        if hasattr(self.config, "push_recent_dir"):
            self.config.push_recent_dir(out_dir, "image_save")
        if failed:
            self.log(f"批量保存图片完成：成功 {saved_count}，失败 {len(failed)}；{'; '.join(failed[:5])}")
            self.toast(f"已保存 {saved_count} 张，失败 {len(failed)} 张", "warning")
        else:
            self.log(f"批量保存图片完成：共 {saved_count} 张，目录：{out_dir}")
            self.toast(f"已保存 {saved_count} 张图片到 {out_dir.name or out_dir}", "success")

    def _open_selected_file(self) -> None:
        record = self._selected_result_record()
        if not record:
            self.toast("请先选择一条处理结果", "warning")
            return
        for candidate in (record.get("output"), record.get("file")):
            if candidate and Path(str(candidate)).is_file():
                open_path_external(Path(str(candidate)))
                self.log(f"打开批量文件：{candidate}")
                return
        self.toast("对应文件不存在或已被移动", "warning")

    def _on_result_double_click(self, item: QTreeWidgetItem, _column: int) -> None:
        rec = item.data(0, Qt.ItemDataRole.UserRole) if item is not None else None
        if not isinstance(rec, dict):
            return
        exists = any(p and Path(str(p)).is_file() for p in (rec.get("output"), rec.get("file")))
        if exists:
            self._open_selected_file()
        else:
            self._copy_selected_result()

    def _retry_failed(self) -> None:
        targets = [rec for rec in self._results if rec.get("status") in ("失败", "跳过")]
        if not targets:
            self.toast("没有需要重试的失败/跳过项", "info")
            return
        if self.app.busy:
            self.toast("已有任务正在运行，请等待完成或取消", "warning")
            return
        existing = [rec for rec in targets if Path(rec.get("file", "")).exists()]
        missing = len(targets) - len(existing)
        if not existing:
            self.toast("失败/跳过项对应的源文件均已不存在", "warning")
            return
        self._files = [rec["file"] for rec in existing]
        self._rel_paths = {}
        for rec in existing:
            self._rel_paths[rec["file"]] = rec.get("relative") or Path(rec["file"]).name
        self._rebuild_file_tree()
        msg = f"将重试 {len(existing)} 个失败/跳过项"
        if missing:
            msg += f"（{missing} 个源文件已不存在，已忽略）"
        self.toast(msg, "info")
        self.log(msg)
        self._start()

    def _open_output_dir(self) -> None:
        if self.operation.currentIndex() == 0 and self._extract_payload_kind() != 0:
            out = self.extract_output_dir.get().strip()
        else:
            out = self.output_dir.get().strip()
        if not out:
            self.toast("请先选择输出目录", "warning")
            return
        path = Path(out).expanduser()
        try:
            path.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            self.toast(f"无法创建输出目录：{exc}", "error")
            return
        open_path_external(path)
        self.log(f"打开批量输出目录：{path}")

    def _on_done(self, data: dict) -> None:
        set_active(self.run_btn, True)
        set_active(self.cancel_btn, False)
        self.progress.setValue(100)
        status_text = "已取消" if data.get("cancelled") else "完成"
        self.progress_label.setText(f"{status_text}：已处理 {data.get('completed', 0)}/{data.get('total', 0)} 项")
        self.log(f"批量任务{status_text}：{data.get('completed', 0)}/{data.get('total', 0)}")
        self._refresh_result_view()
        failed = sum(1 for r in self._results if r.get("status") == "失败")
        skipped = sum(1 for r in self._results if r.get("status") == "跳过")
        if data.get("cancelled"):
            self.toast(f"批量任务已取消：已处理 {data.get('completed', 0)}/{data.get('total', 0)} 项", "warning")
        elif failed or skipped:
            self.toast(f"批量任务完成：成功 {len(self._results) - failed - skipped} / 失败 {failed} / 跳过 {skipped}",
                       "warning")
        else:
            self.toast(f"批量任务完成：全部成功（{len(self._results)} 项）", "success")
        self.app.emit("task_finished", "batch", data)

    def _on_error(self, exc: Exception, tb: str) -> None:
        set_active(self.run_btn, True)
        set_active(self.cancel_btn, False)
        self.progress_label.setText(f"批量任务失败：{exc}")
        self.log(f"批量任务失败：{exc}\n{tb}")
        self.toast(f"批量任务失败：{exc}", "error")

    # ------------------------------------------------------------------ 导出
    def _reset_export_state(self) -> None:
        self._last_export_path = None
        self.export_path_label.setText("尚未导出")
        set_active(self.open_export_btn, False)
        set_active(self.reveal_export_btn, False)

    def _open_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", "warning")
            return
        target = Path(self._last_export_path)
        if not target.is_file():
            self.toast(f"导出文件不存在：{target}", "error")
            return
        open_path_external(target)

    def _reveal_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", "warning")
            return
        target = Path(self._last_export_path)
        if not target.is_file():
            self.toast(f"导出文件不存在：{target}", "error")
            return
        open_path_external(target.parent)

    def _export(self, fmt: str) -> None:
        if not self._results:
            self.toast("暂无批量结果可导出", "warning")
            return
        default = "batch_results." + fmt
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("batch_export") or ""
        if not initial_dir:
            initial_dir = self.output_dir.get() or str(self.config.get("default_output_dir", "") or "") or str(Path.home())
        filetypes = "JSON (*.json)" if fmt == "json" else "CSV (*.csv)"
        path, _ = QFileDialog.getSaveFileName(self, f"导出批量结果 {fmt.upper()}",
                                              str(Path(initial_dir) / default), filetypes)
        if not path:
            return
        if not Path(path).suffix:
            path += "." + fmt
        try:
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "batch_export")
            self._export_to_path(path, fmt, reveal=False)
        except Exception as exc:  # noqa: BLE001
            self.log(f"导出批量结果失败：{exc}")
            self.toast(f"导出失败：{exc}", "error")

    def _export_to_path(self, path: str, fmt: str, reveal: bool = True) -> str:
        """把批量结果写入指定 JSON/CSV 文件，并更新界面上的导出文件位置。"""
        target = Path(path).expanduser().resolve()
        target.parent.mkdir(parents=True, exist_ok=True)
        if fmt == "json":
            target.write_text(json.dumps(self._results, ensure_ascii=False, indent=2), encoding="utf-8")
        else:
            keys = ["file", "name", "relative", "index", "status", "summary", "output", "error",
                    "action", "extract_mode", "text", "payload", "payload_kind", "payload_hex",
                    "bit_count", "binary_size", "algorithm", "algorithm_name",
                    "extended", "confidence", "frame_bits", "block_count", "width", "height",
                    "elapsed_ms"]
            with open(target, "w", newline="", encoding="utf-8-sig") as fh:
                writer = csv.DictWriter(fh, fieldnames=keys, extrasaction="ignore")
                writer.writeheader()
                for row in self._results:
                    writer.writerow(row)
        self._last_export_path = str(target)
        text = str(target)
        self.export_path_label.setText(text if len(text) <= 68 else "…" + text[-65:])
        self.export_path_label.setToolTip(text)
        set_active(self.open_export_btn, True)
        set_active(self.reveal_export_btn, True)
        self.log(f"批量结果已导出：{target}")
        self.toast(f"已导出：{target.name}", "success")
        if reveal:
            open_path_external(target.parent)
        return str(target)

    def focus_primary_path(self) -> bool:
        if self.operation.currentIndex() == 1:
            self.output_dir.focus_entry()
        else:
            self.choose_btn.setFocus()
        return True
