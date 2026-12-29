"""接口批量提取页签（PySide6）：接口分页自动遍历与 URL 文本两种来源，下载并提取水印。"""

from __future__ import annotations

import csv
import json
import re
import shutil
import tempfile
from pathlib import Path
from urllib.parse import unquote, urlparse
from typing import Any, Optional

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QAbstractItemView, QButtonGroup, QCheckBox, QComboBox, QDoubleSpinBox, QFileDialog,
    QGridLayout, QHBoxLayout, QHeaderView, QLabel, QLineEdit, QPlainTextEdit,
    QProgressBar, QRadioButton, QSpinBox, QSplitter, QStackedWidget, QTreeWidget,
    QTreeWidgetItem, QVBoxLayout, QWidget,
)

from .. import api_batch
from ..api_batch import ApiBatchConfig, ApiBatchError
from .common import (
    BaseTab, Card, ImagePreview, ResultPanel, asset_pixmap, copy_to_clipboard,
    format_bytes, make_button, make_label, make_scroll_body, make_text_edit,
    open_path_external, parse_float, parse_int, save_image_to_path,
)

PAGINATION_MODES = [
    ("auto", "自动（占位符 / 查询参数）"),
    ("template", "占位符 {page} / {page_size}"),
    ("query", "查询参数（page / page_size）"),
    ("none", "不分页（仅起始页）"),
]

SEPARATOR_CHOICES = (",", ";", "|", "\\n", "空格")


def _middle_ellipsis(text: str, limit: int = 68) -> str:
    if len(text) <= limit:
        return text
    head = max(8, (limit - 1) // 2)
    tail = max(8, limit - 1 - head)
    return text[:head] + "…" + text[-tail:]


class ApiBatchTab(BaseTab):
    """接口批量提取水印页签：接口分页 / URL 文本。"""

    title = "接口批量提取"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._current_source = "api"
        self._url_total = 0
        self._fetch_done = False
        self._results: list[dict] = []
        self._item_records: dict[int, dict] = {}
        self._gallery_cache: Optional[list[tuple[Path, dict, QTreeWidgetItem]]] = None
        self._last_fetch: dict = {}
        self._last_summary: dict = {}
        self._preview_dir: Optional[str] = None
        self._last_export_path: Optional[str] = None
        self._building = True
        self._build_ui()
        self._load_config()
        self._building = False
        self._toggle_advanced()
        self._toggle_source()
        self._update_url_count()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)

        # 数据来源
        source_card = Card("数据来源")
        self.source_card = source_card
        srow = QHBoxLayout()
        self.source_api_radio = QRadioButton("接口分页（自动遍历分页与字段解析）")
        self.source_url_radio = QRadioButton("URL 文本（直接粘贴图片链接）")
        self.source_group = QButtonGroup(self)
        self.source_group.addButton(self.source_api_radio, 0)
        self.source_group.addButton(self.source_url_radio, 1)
        self.source_api_radio.setChecked(True)
        self.source_api_radio.toggled.connect(self._toggle_source)
        srow.addWidget(self.source_api_radio)
        srow.addWidget(self.source_url_radio)
        srow.addStretch(1)
        source_card.body.addLayout(srow)
        desc = make_label("接口模式：请求接口并自动遍历所有分页，从指定字段解析一个或多个图片 URL（按分隔符拆分），"
                          "并发下载图片并提取隐藏水印；URL 文本模式：直接粘贴链接或包含链接的任意文本。完成后可筛选、复制与导出 JSON/CSV。",
                          "hint")
        desc.setWordWrap(True)
        source_card.body.addWidget(desc)
        body.addWidget(source_card)

        # URL 文本
        self.url_text_box = Card("URL 文本")
        ut_desc = make_label("直接粘贴图片 URL（每行一个），也可粘贴包含链接的任意文本；自动识别 http/https 链接并按出现顺序去重，"
                             "完整保留 URL 内的括号（如 V1.0(1)、(UU18)）。", "hint")
        ut_desc.setWordWrap(True)
        self.url_text_box.body.addWidget(ut_desc)
        self.url_text = make_text_edit("在此粘贴包含图片 URL 的文本…")
        self.url_text.setMinimumHeight(120)
        self.url_text.setMaximumHeight(180)
        self.url_text.textChanged.connect(self._update_url_count)
        self.url_text_box.body.addWidget(self.url_text)
        ut_tools = QHBoxLayout()
        self.paste_url_btn = make_button("从剪贴板粘贴", "secondary", self._paste_url_text)
        self.clear_url_btn = make_button("清空", "secondary", self._clear_url_text)
        ut_tools.addWidget(self.paste_url_btn)
        ut_tools.addWidget(self.clear_url_btn)
        self.url_count_label = make_label("识别到 0 个 URL（去重后）", "muted")
        ut_tools.addWidget(self.url_count_label)
        ut_tools.addStretch(1)
        self.url_text_box.body.addLayout(ut_tools)
        url_opts = QHBoxLayout()
        url_opts.setSpacing(10)
        url_opts.addWidget(make_label("并发", "muted"))
        self.url_workers_spin = QSpinBox()
        self.url_workers_spin.setRange(1, 16)
        self.url_workers_spin.setValue(4)
        self.url_workers_spin.setFixedWidth(70)
        url_opts.addWidget(self.url_workers_spin)
        url_opts.addWidget(make_label("超时(秒)", "muted"))
        self.url_timeout_spin = QDoubleSpinBox()
        self.url_timeout_spin.setRange(0.1, 600.0)
        self.url_timeout_spin.setDecimals(1)
        self.url_timeout_spin.setValue(15.0)
        self.url_timeout_spin.setFixedWidth(90)
        url_opts.addWidget(self.url_timeout_spin)
        url_opts.addWidget(make_label("最大图片数", "muted"))
        self.url_max_images_spin = QSpinBox()
        self.url_max_images_spin.setRange(0, 1000000)
        self.url_max_images_spin.setValue(0)
        self.url_max_images_spin.setFixedWidth(90)
        url_opts.addWidget(self.url_max_images_spin)
        url_opts.addStretch(1)
        self.url_text_box.body.addLayout(url_opts)
        self.url_dw_cb = QCheckBox("下载图片时携带请求头（鉴权图片需要，在高级设置填写）")
        self.url_dw_cb.toggled.connect(self._sync_dw_from_url)
        self.url_text_box.body.addWidget(self.url_dw_cb)
        body.addWidget(self.url_text_box)

        # 接口配置
        self.api_box = Card("接口配置")
        self.url_edit = QLineEdit()
        self.url_edit.setPlaceholderText("例如：https://api.example.com/list?page={page}&page_size={page_size}")
        url_row = QHBoxLayout()
        url_row.addWidget(make_label("请求地址", "muted"))
        url_row.addWidget(self.url_edit, 1)
        self.api_box.body.addLayout(url_row)
        hint = make_label("示例：https://api.example.com/list?page={page}&page_size={page_size}", "hint")
        self.api_box.body.addWidget(hint)

        opt = QGridLayout()
        opt.setHorizontalSpacing(8)
        opt.setVerticalSpacing(8)
        opt.addWidget(make_label("请求方式", "muted"), 0, 0)
        self.method_box = QComboBox()
        self.method_box.addItems(["GET", "POST"])
        self.method_box.setFixedWidth(90)
        opt.addWidget(self.method_box, 0, 1)
        opt.addWidget(make_label("分页方式", "muted"), 0, 2)
        self.pagination_box = QComboBox()
        self.pagination_box.addItems([label for _, label in PAGINATION_MODES])
        self.pagination_box.setMinimumWidth(240)
        opt.addWidget(self.pagination_box, 0, 3)
        opt.addWidget(make_label("起始页", "muted"), 0, 4)
        self.start_page_spin = QSpinBox()
        self.start_page_spin.setRange(0, 1000000)
        self.start_page_spin.setValue(1)
        self.start_page_spin.setFixedWidth(85)
        opt.addWidget(self.start_page_spin, 0, 5)
        opt.addWidget(make_label("每页数量", "muted"), 0, 6)
        self.page_size_spin = QSpinBox()
        self.page_size_spin.setRange(1, 1000000)
        self.page_size_spin.setValue(20)
        self.page_size_spin.setFixedWidth(95)
        opt.addWidget(self.page_size_spin, 0, 7)

        opt.addWidget(make_label("最大页数", "muted"), 1, 0)
        self.max_pages_spin = QSpinBox()
        self.max_pages_spin.setRange(0, 100000)
        self.max_pages_spin.setValue(0)
        self.max_pages_spin.setFixedWidth(95)
        self.max_pages_spin.setToolTip("0 表示不限制，请求到空页、重复页或总页数字段结束")
        opt.addWidget(self.max_pages_spin, 1, 1)
        opt.addWidget(make_label("并发", "muted"), 1, 2)
        self.workers_spin = QSpinBox()
        self.workers_spin.setRange(1, 16)
        self.workers_spin.setValue(4)
        self.workers_spin.setFixedWidth(90)
        opt.addWidget(self.workers_spin, 1, 3, Qt.AlignmentFlag.AlignLeft)
        opt.addWidget(make_label("超时(秒)", "muted"), 1, 4)
        self.timeout_spin = QDoubleSpinBox()
        self.timeout_spin.setRange(0.1, 600.0)
        self.timeout_spin.setDecimals(1)
        self.timeout_spin.setValue(15.0)
        self.timeout_spin.setFixedWidth(90)
        opt.addWidget(self.timeout_spin, 1, 5)
        opt.addWidget(make_label("最大图片数", "muted"), 1, 6)
        self.max_images_spin = QSpinBox()
        self.max_images_spin.setRange(0, 1000000)
        self.max_images_spin.setValue(0)
        self.max_images_spin.setFixedWidth(95)
        self.max_images_spin.setToolTip("0 表示不限制")
        opt.addWidget(self.max_images_spin, 1, 7)
        opt.setColumnStretch(8, 1)
        self.api_box.body.addLayout(opt)
        hint2 = make_label("地址/请求体可用 {page}、{page_size}、{offset} 占位符；自动模式下有 {page}/{offset} 走占位符分页，"
                           "否则自动追加查询参数。最大页数填 0 表示一直请求到空页、重复页或总页数字段结束。", "hint")
        hint2.setWordWrap(True)
        self.api_box.body.addWidget(hint2)
        body.addWidget(self.api_box)

        # 响应字段
        self.fields_box = Card("响应字段")
        fields = QGridLayout()
        fields.setHorizontalSpacing(8)
        fields.setVerticalSpacing(6)
        fields.addWidget(make_label("数据列表字段路径", "muted"), 0, 0)
        self.data_path_edit = QLineEdit()
        self.data_path_edit.setPlaceholderText("留空表示响应根节点，例如 data.list")
        fields.addWidget(self.data_path_edit, 0, 1)
        fields.addWidget(make_label("图片 URL 字段", "muted"), 0, 2)
        self.url_field_edit = QLineEdit()
        self.url_field_edit.setPlaceholderText("例如 data.list[0].url 或 images")
        fields.addWidget(self.url_field_edit, 0, 3)
        fields.addWidget(make_label("URL 分隔符", "muted"), 0, 4)
        self.separator_box = QComboBox()
        self.separator_box.setEditable(True)
        self.separator_box.addItems(SEPARATOR_CHOICES)
        self.separator_box.setFixedWidth(80)
        self.separator_box.setCurrentText(",")
        fields.addWidget(self.separator_box, 0, 5)
        fields.setColumnStretch(1, 1)
        fields.setColumnStretch(3, 1)
        self.fields_box.body.addLayout(fields)
        fhint = make_label('字段路径支持 data.list、data.list[0].url、data["url"]；留空数据路径表示响应根节点。'
                           '字段值含多个图片 URL 时按分隔符拆分（支持 \\n、\\t、空格写法，留空表示整个字段值就是一个 URL）；'
                           '字段值是字符串数组时会自动展开。', "hint")
        fhint.setWordWrap(True)
        self.fields_box.body.addWidget(fhint)
        body.addWidget(self.fields_box)

        # 高级设置（请求头/请求体等在 URL 文本模式也可用）
        self.adv_box = Card("高级设置")
        self.adv_cb = QCheckBox("显示高级设置（请求头、POST 请求体、分页参数名、总页数字段、总记录数字段、是否还有下一页等）")
        self.adv_cb.toggled.connect(self._toggle_advanced)
        self.adv_box.body.addWidget(self.adv_cb)
        self.adv_content = QWidget()
        adv_layout = QVBoxLayout(self.adv_content)
        adv_layout.setContentsMargins(0, 0, 0, 0)
        adv_layout.setSpacing(6)
        adv_layout.addWidget(make_label("请求头（每行 Key: Value；接口模式与 URL 文本下载共用）", "muted"))
        self.headers_text = make_text_edit("每行一个请求头，例如 Authorization: Bearer <token>")
        self.headers_text.setFixedHeight(78)
        self.headers_text.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        adv_layout.addWidget(self.headers_text)
        adv_layout.addWidget(make_label("例如：Authorization: Bearer <token>    X-Request-Id: demo", "hint"))
        adv_layout.addWidget(make_label("POST 请求体（JSON，可含 {page} / {page_size} / {offset}）", "muted"))
        self.body_text = make_text_edit('例如 {"page": {page}, "pageSize": {page_size}}')
        self.body_text.setFixedHeight(78)
        self.body_text.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        self.body_text.setPlainText("{}")
        adv_layout.addWidget(self.body_text)
        adv_layout.addWidget(make_label('例如：{"page": {page}, "pageSize": {page_size}, "status": "done"}', "hint"))

        adv_grid = QGridLayout()
        adv_grid.setHorizontalSpacing(8)
        adv_grid.setVerticalSpacing(6)
        adv_grid.addWidget(make_label("页码参数名", "muted"), 0, 0)
        self.page_param_edit = QLineEdit("page")
        self.page_param_edit.setMaximumWidth(110)
        adv_grid.addWidget(self.page_param_edit, 0, 1)
        adv_grid.addWidget(make_label("每页数量参数名", "muted"), 0, 2)
        self.page_size_param_edit = QLineEdit("page_size")
        self.page_size_param_edit.setMaximumWidth(110)
        adv_grid.addWidget(self.page_size_param_edit, 0, 3)
        adv_grid.addWidget(make_label("（仅查询参数分页时生效）", "hint"), 0, 4)
        adv_grid.setColumnStretch(5, 1)
        adv_layout.addLayout(adv_grid)
        adv_grid2 = QGridLayout()
        adv_grid2.setHorizontalSpacing(8)
        adv_grid2.setVerticalSpacing(6)
        adv_grid2.addWidget(make_label("总页数字段路径", "muted"), 0, 0)
        self.total_pages_path_edit = QLineEdit()
        self.total_pages_path_edit.setPlaceholderText("例如 data.totalPages")
        adv_grid2.addWidget(self.total_pages_path_edit, 0, 1)
        adv_grid2.addWidget(make_label("总记录数字段路径", "muted"), 0, 2)
        self.total_count_path_edit = QLineEdit()
        self.total_count_path_edit.setPlaceholderText("例如 TotalAccount")
        adv_grid2.addWidget(self.total_count_path_edit, 0, 3)
        adv_grid2.addWidget(make_label("是否还有下一页字段", "muted"), 0, 4)
        self.has_more_path_edit = QLineEdit()
        self.has_more_path_edit.setPlaceholderText("例如 data.hasMore")
        adv_grid2.addWidget(self.has_more_path_edit, 0, 5)
        adv_layout.addLayout(adv_grid2)
        adv_hint = make_label("总页数/总记录数/是否还有下一页为可选字段，例如 TotalAccount、data.totalPages、data.hasMore；"
                              "配置后按接口返回值判断是否继续翻页，不配置则默认翻到空页/重复页为止。", "hint")
        adv_hint.setWordWrap(True)
        adv_layout.addWidget(adv_hint)
        self.download_with_headers_cb = QCheckBox("下载图片时携带请求头（鉴权图片需要）")
        self.download_with_headers_cb.toggled.connect(self._sync_dw_from_api)
        adv_layout.addWidget(self.download_with_headers_cb)
        self.adv_box.body.addWidget(self.adv_content)
        body.addWidget(self.adv_box)

        # 操作
        self.action_card = Card("操作")
        action_row = QHBoxLayout()
        action_row.setSpacing(8)
        self.run_btn = make_button("开始请求并提取", "primary", self._run)
        self.preview_btn = make_button("解析第一页预览", "secondary", self._preview)
        self.cancel_btn = make_button("取消", "secondary", self._cancel)
        self.cancel_btn.setEnabled(False)
        self.clear_results_btn = make_button("清空结果", "secondary", self._clear_results)
        for btn in (self.run_btn, self.preview_btn, self.cancel_btn, self.clear_results_btn):
            action_row.addWidget(btn)
        self.progress = QProgressBar()
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        self.progress.setMinimumWidth(170)
        action_row.addWidget(self.progress, 1)
        self.action_card.body.addLayout(action_row)
        self.status_label = make_label("就绪", "muted")
        self.action_card.body.addWidget(self.status_label)
        self.error_label = QLabel("")
        self.error_label.setObjectName("error")
        self.error_label.setWordWrap(True)
        self.error_label.setVisible(False)
        self.action_card.body.addWidget(self.error_label)
        body.addWidget(self.action_card)

        # 提取结果
        self.result_card = Card("提取结果")
        rbar = QHBoxLayout()
        self.stats_label = make_label("尚未开始", "muted")
        rbar.addWidget(self.stats_label)
        rbar.addStretch(1)
        self.only_failed = QCheckBox("只看失败/已取消")
        self.only_failed.toggled.connect(self._on_only_failed_toggled)
        rbar.addWidget(self.only_failed)
        self.only_success = QCheckBox("只看成功")
        self.only_success.toggled.connect(self._on_only_success_toggled)
        rbar.addWidget(self.only_success)
        self.result_card.body.addLayout(rbar)

        tools = QHBoxLayout()
        tools.setSpacing(8)
        self.export_json_btn = make_button("导出 JSON…", "secondary", lambda: self._export("json"))
        self.export_csv_btn = make_button("导出 CSV…", "secondary", lambda: self._export("csv"))
        self.save_all_images_btn = make_button("保存全部图片…", "secondary", self._save_all_images)
        self.copy_all_btn = make_button("复制全部水印文本", "secondary", self._copy_all_texts)
        self.export_json_btn.setEnabled(False)
        self.export_csv_btn.setEnabled(False)
        self.save_all_images_btn.setEnabled(False)
        tools.addWidget(self.export_json_btn)
        tools.addWidget(self.export_csv_btn)
        tools.addWidget(self.save_all_images_btn)
        tools.addWidget(self.copy_all_btn)
        tools.addStretch(1)
        self.result_card.body.addLayout(tools)

        exp_row = QHBoxLayout()
        exp_row.setSpacing(8)
        exp_row.addWidget(make_label("导出文件：", "muted"))
        self.export_path_label = make_label("尚未导出", "muted")
        self.export_path_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        exp_row.addWidget(self.export_path_label, 1)
        self.open_export_btn = make_button("打开文件", "secondary", self._open_export_file)
        self.reveal_export_btn = make_button("打开所在目录", "secondary", self._reveal_export_file)
        self.open_export_btn.setEnabled(False)
        self.reveal_export_btn.setEnabled(False)
        exp_row.addWidget(self.open_export_btn)
        exp_row.addWidget(self.reveal_export_btn)
        self.result_card.body.addLayout(exp_row)

        split = QSplitter(Qt.Orientation.Horizontal)
        split.setMinimumHeight(450)
        self.splitter = split
        self.result_stack = QStackedWidget()
        empty = QWidget()
        empty_layout = QVBoxLayout(empty)
        empty_layout.setSpacing(4)
        empty_layout.setContentsMargins(12, 4, 12, 8)
        empty_art = QLabel()
        empty_art.setAlignment(Qt.AlignmentFlag.AlignCenter)
        empty_art.setPixmap(asset_pixmap("empty_api.png", 280, 115))
        empty_layout.addWidget(empty_art)
        self.empty_label = QLabel("尚未执行接口请求\n\n填写接口地址与字段路径后点击“开始请求并提取”")
        self.empty_label.setObjectName("hint")
        self.empty_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.empty_label.setWordWrap(True)
        empty_layout.addWidget(self.empty_label)
        self.result_stack.addWidget(empty)
        self.tree = QTreeWidget()
        self.tree.setColumnCount(5)
        self.tree.setHeaderLabels(["序号", "状态", "水印信息 / 错误", "图片 URL", "耗时"])
        self.tree.setRootIsDecorated(False)
        self.tree.setAlternatingRowColors(True)
        self.tree.setSelectionMode(QAbstractItemView.SelectionMode.SingleSelection)
        self.tree.header().setSectionResizeMode(0, QHeaderView.ResizeMode.ResizeToContents)
        self.tree.header().setSectionResizeMode(1, QHeaderView.ResizeMode.ResizeToContents)
        self.tree.header().setSectionResizeMode(2, QHeaderView.ResizeMode.Stretch)
        self.tree.header().setSectionResizeMode(3, QHeaderView.ResizeMode.Stretch)
        self.tree.header().setSectionResizeMode(4, QHeaderView.ResizeMode.ResizeToContents)
        self.tree.setColumnWidth(0, 54)
        self.tree.setColumnWidth(1, 66)
        self.tree.itemSelectionChanged.connect(self._on_select)
        self.tree.itemDoubleClicked.connect(self._on_double_click)
        self.result_stack.addWidget(self.tree)
        split.addWidget(self.result_stack)

        detail = QWidget()
        detail.setMinimumWidth(360)
        detail.setMaximumWidth(470)
        detail_layout = QVBoxLayout(detail)
        detail_layout.setContentsMargins(10, 0, 0, 0)
        detail_layout.setSpacing(6)
        dbar = QHBoxLayout()
        dbar.addWidget(make_label("识别结果", "section"))
        dbar.addStretch(1)
        self.copy_text_btn = make_button("复制水印", "secondary", self._copy_selected_text)
        self.copy_url_btn = make_button("复制 URL", "secondary", self._copy_selected_url)
        self.save_image_btn = make_button("保存图片…", "secondary", self._save_selected_image)
        self.copy_text_btn.setEnabled(False)
        self.copy_url_btn.setEnabled(False)
        self.save_image_btn.setEnabled(False)
        dbar.addWidget(self.copy_text_btn)
        dbar.addWidget(self.copy_url_btn)
        dbar.addWidget(self.save_image_btn)
        detail_layout.addLayout(dbar)
        # 固定预览与结果面板高度，避免切换记录时视图抖动
        self.preview_holder = QWidget()
        self.preview_holder.setFixedHeight(136)
        ph_layout = QVBoxLayout(self.preview_holder)
        ph_layout.setContentsMargins(0, 0, 0, 0)
        ph_layout.setSpacing(2)
        self.result_preview = ImagePreview(self.preview_holder, min_height=138)
        ph_layout.addWidget(self.result_preview, 1)
        self.preview_info_label = make_label("", "hint")
        self.preview_info_label.setWordWrap(True)
        self.preview_info_label.setFixedHeight(20)
        ph_layout.addWidget(self.preview_info_label)
        detail_layout.addWidget(self.preview_holder)
        self.result_panel = ResultPanel(detail, height=180, copy_text="复制完整结果",
                                        placeholder="在左侧列表选择一条记录，可查看完整水印文本、算法、置信度与错误详情。")
        # 结果文本/明细/提示各自固定高度：有无明细时面板高度自然紧凑，切换记录时不抖动、不重叠
        self.result_panel.text_edit.setFixedHeight(180)
        self.result_panel.details_label.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
        self.result_panel.details_label.setFixedHeight(128)
        self.result_panel.hint_label.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
        self.result_panel.hint_label.setFixedHeight(36)
        self.result_text = self.result_panel.text_edit
        detail_layout.addWidget(self.result_panel)
        detail_layout.addStretch(1)
        split.addWidget(detail)
        split.setStretchFactor(0, 3)
        split.setStretchFactor(1, 2)
        self.result_card.body.addWidget(split)
        body.addWidget(self.result_card)

    # ------------------------------------------------------------------ 配置
    def _set_error(self, message: str) -> None:
        self.error_label.setText(message or "")
        self.error_label.setVisible(bool(message))

    def _update_url_count(self) -> None:
        try:
            count = len(api_batch.parse_url_text(self.url_text.toPlainText()))
            self.url_count_label.setText(f"识别到 {count} 个 URL（去重后）")
        except Exception:  # noqa: BLE001
            pass

    def _paste_url_text(self) -> None:
        from PySide6.QtGui import QGuiApplication
        clipboard = QGuiApplication.clipboard()
        text = clipboard.text() if clipboard is not None else ""
        if not text.strip():
            self.toast("剪贴板中没有可粘贴的文本", "warning")
            return
        current = self.url_text.toPlainText()
        if current and not current.endswith("\n"):
            current += "\n"
        self.url_text.setPlainText(current + text.strip() + "\n")
        self._update_url_count()

    def _clear_url_text(self) -> None:
        self.url_text.clear()
        self._set_error("")
        self._update_url_count()

    def _toggle_advanced(self, *_args) -> None:
        self.adv_content.setVisible(bool(self.adv_cb.isChecked()))

    def _sync_dw_from_url(self, checked: bool) -> None:
        if self.download_with_headers_cb.isChecked() != checked:
            self.download_with_headers_cb.blockSignals(True)
            self.download_with_headers_cb.setChecked(checked)
            self.download_with_headers_cb.blockSignals(False)

    def _sync_dw_from_api(self, checked: bool) -> None:
        if self.url_dw_cb.isChecked() != checked:
            self.url_dw_cb.blockSignals(True)
            self.url_dw_cb.setChecked(checked)
            self.url_dw_cb.blockSignals(False)

    def _load_config(self) -> None:
        section = self.config.get("api", {})
        if not isinstance(section, dict) or not section:
            return
        try:
            self.url_edit.setText(str(section.get("url", "")))
            self.method_box.setCurrentText(str(section.get("method", "GET")).upper()
                                          if str(section.get("method", "GET")).upper() in ("GET", "POST") else "GET")
            mode = str(section.get("pagination_mode", "auto"))
            for i, (key, _label) in enumerate(PAGINATION_MODES):
                if key == mode:
                    self.pagination_box.setCurrentIndex(i)
                    break
            self.start_page_spin.setValue(int(float(str(section.get("start_page", 1)))))
            self.page_size_spin.setValue(int(float(str(section.get("page_size", 20)))))
            self.max_pages_spin.setValue(int(float(str(section.get("max_pages", 0)))))
            workers = int(float(str(section.get("workers", 4))))
            timeout = float(str(section.get("timeout", 15)))
            max_images = int(float(str(section.get("max_images", 0))))
            self.workers_spin.setValue(workers)
            self.url_workers_spin.setValue(workers)
            self.timeout_spin.setValue(timeout)
            self.url_timeout_spin.setValue(timeout)
            self.max_images_spin.setValue(max_images)
            self.url_max_images_spin.setValue(max_images)
            self.page_param_edit.setText(str(section.get("page_param", "page")))
            self.page_size_param_edit.setText(str(section.get("page_size_param", "page_size")))
            self.total_pages_path_edit.setText(str(section.get("total_pages_path", "")))
            self.total_count_path_edit.setText(str(section.get("total_count_path", "")))
            self.has_more_path_edit.setText(str(section.get("has_more_path", "")))
            self.data_path_edit.setText(str(section.get("data_path", "")))
            self.url_field_edit.setText(str(section.get("url_field", "")))
            self.separator_box.setCurrentText(str(section.get("separator", ",")))
            source_mode = str(section.get("source_mode", "api"))
            if source_mode == "url_text":
                self.source_url_radio.setChecked(True)
            else:
                self.source_api_radio.setChecked(True)
            url_text = str(section.get("url_text", ""))
            if url_text:
                self.url_text.setPlainText(url_text)
            dw = bool(section.get("download_with_headers", False))
            self.url_dw_cb.setChecked(dw)
            self.download_with_headers_cb.setChecked(dw)
            headers = str(section.get("headers", ""))
            if headers:
                self.headers_text.setPlainText(headers)
            body = str(section.get("body_template", "{}"))
            if body:
                self.body_text.setPlainText(body)
            if headers or section.get("body_template", "{}") not in ("", "{}") \
                    or section.get("total_pages_path") or section.get("total_count_path") \
                    or section.get("has_more_path") or dw:
                self.adv_cb.setChecked(True)
        except Exception as exc:  # noqa: BLE001
            self.log(f"载入接口配置失败：{exc}")

    def _active_workers(self) -> int:
        return int(self.url_workers_spin.value() if self._source_key() == "url_text" else self.workers_spin.value())

    def _active_timeout(self) -> float:
        return float(self.url_timeout_spin.value() if self._source_key() == "url_text" else self.timeout_spin.value())

    def _active_max_images(self) -> int:
        return int(self.url_max_images_spin.value() if self._source_key() == "url_text" else self.max_images_spin.value())

    def _save_config(self) -> None:
        try:
            data = {
                "url": self.url_edit.text().strip(),
                "method": self.method_box.currentText().strip().upper(),
                "pagination_mode": self._pagination_mode(),
                "start_page": str(self.start_page_spin.value()),
                "page_size": str(self.page_size_spin.value()),
                "max_pages": str(self.max_pages_spin.value()),
                "workers": str(self._active_workers()),
                "page_param": self.page_param_edit.text().strip(),
                "page_size_param": self.page_size_param_edit.text().strip(),
                "timeout": str(self._active_timeout()),
                "max_images": str(self._active_max_images()),
                "total_pages_path": self.total_pages_path_edit.text().strip(),
                "total_count_path": self.total_count_path_edit.text().strip(),
                "has_more_path": self.has_more_path_edit.text().strip(),
                "data_path": self.data_path_edit.text().strip(),
                "url_field": self.url_field_edit.text().strip(),
                "separator": self.separator_box.currentText(),
                "source_mode": self._source_key(),
                "url_text": self.url_text.toPlainText(),
                "download_with_headers": bool(self.url_dw_cb.isChecked()),
                "headers": self.headers_text.toPlainText(),
                "body_template": self.body_text.toPlainText(),
            }
            self.config.set("api", data)
            if hasattr(self.config, "save"):
                self.config.save()
        except Exception as exc:  # noqa: BLE001
            self.log(f"保存接口配置失败：{exc}")

    def _pagination_mode(self) -> str:
        index = self.pagination_box.currentIndex()
        if 0 <= index < len(PAGINATION_MODES):
            return PAGINATION_MODES[index][0]
        return "auto"

    def _collect_config(self) -> ApiBatchConfig:
        method = self.method_box.currentText().strip().upper()
        if method not in ("GET", "POST"):
            method = "GET"
        cfg = ApiBatchConfig(
            url_template=self.url_edit.text().strip(),
            method=method,
            headers=self.headers_text.toPlainText(),
            body_template=self.body_text.toPlainText(),
            pagination_mode=self._pagination_mode(),
            start_page=int(self.start_page_spin.value()),
            page_size=int(self.page_size_spin.value()),
            max_pages=int(self.max_pages_spin.value()),
            page_param=self.page_param_edit.text().strip() or "page",
            page_size_param=self.page_size_param_edit.text().strip(),
            total_pages_path=self.total_pages_path_edit.text().strip(),
            total_count_path=self.total_count_path_edit.text().strip(),
            has_more_path=self.has_more_path_edit.text().strip(),
            data_path=self.data_path_edit.text().strip(),
            url_field=self.url_field_edit.text().strip(),
            separator=self.separator_box.currentText(),
            timeout=float(self.timeout_spin.value()),
            workers=int(self.workers_spin.value()),
            max_images=int(self.max_images_spin.value()),
            download_with_headers=bool(self.download_with_headers_cb.isChecked()),
        )
        return cfg.normalized()

    def _prepare_config(self) -> Optional[ApiBatchConfig]:
        self._set_error("")
        try:
            return self._collect_config()
        except ApiBatchError as exc:
            self._set_error(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", "error")
            return None
        except Exception as exc:  # noqa: BLE001
            self._set_error(f"参数错误：{exc}")
            self.toast(f"参数错误：{exc}", "error")
            return None

    # ------------------------------------------------------------------ 数据来源
    def _source_key(self) -> str:
        return "url_text" if self.source_url_radio.isChecked() else "api"

    def _toggle_source(self, *_args) -> None:
        key = self._source_key()
        is_url_text = key == "url_text"
        if key != self._current_source:
            # 同步两处共享的并发/超时/最大图片数
            if is_url_text:
                self.url_workers_spin.setValue(self.workers_spin.value())
                self.url_timeout_spin.setValue(self.timeout_spin.value())
                self.url_max_images_spin.setValue(self.max_images_spin.value())
                self.url_dw_cb.setChecked(self.download_with_headers_cb.isChecked())
            else:
                self.workers_spin.setValue(self.url_workers_spin.value())
                self.timeout_spin.setValue(self.url_timeout_spin.value())
                self.max_images_spin.setValue(self.url_max_images_spin.value())
                self.download_with_headers_cb.setChecked(self.url_dw_cb.isChecked())
            self._current_source = key
        self.url_text_box.setVisible(is_url_text)
        self.api_box.setVisible(not is_url_text)
        self.fields_box.setVisible(not is_url_text)
        self.preview_btn.setVisible(not is_url_text)
        self.run_btn.setText("开始提取" if is_url_text else "开始请求并提取")
        if hasattr(self, "empty_label"):
            self._update_empty_state()
            self._update_stats()
        if not self._building:
            self._save_config()

    # ------------------------------------------------------------------ 运行
    def focus_primary_path(self) -> bool:
        if self._source_key() == "url_text":
            self.url_text.setFocus()
        else:
            self.url_edit.setFocus()
            self.url_edit.selectAll()
        return True

    def primary_action(self) -> None:
        self._run()

    def _set_running(self, running: bool) -> None:
        self.run_btn.setEnabled(not running)
        self.preview_btn.setEnabled(not running)
        self.cancel_btn.setEnabled(running)
        self.source_api_radio.setEnabled(not running)
        self.source_url_radio.setEnabled(not running)

    def _cancel(self) -> None:
        self.status_label.setText("正在取消…")
        self.cancel_btn.setEnabled(False)
        self.app.cancel_current()

    def _cleanup_preview_dir(self) -> None:
        if self._preview_dir:
            shutil.rmtree(self._preview_dir, ignore_errors=True)
            self._preview_dir = None

    def _reset_preview_dir(self) -> None:
        self._cleanup_preview_dir()
        try:
            self._preview_dir = tempfile.mkdtemp(prefix="qcore_api_preview_")
        except Exception:  # noqa: BLE001
            self._preview_dir = None

    def on_close(self) -> None:
        self._save_config()
        self._cleanup_preview_dir()

    def _reset_export_state(self) -> None:
        self._last_export_path = None
        self.export_path_label.setText("尚未导出")
        self.open_export_btn.setEnabled(False)
        self.reveal_export_btn.setEnabled(False)

    def _clear_preview(self, message: str = "") -> None:
        self.result_preview.clear(message or "暂无图片预览")
        self.preview_info_label.setText("")

    def _record_image_path(self, record: Optional[dict]) -> Optional[Path]:
        if not record:
            return None
        for key in ("download_path", "preview_path"):
            text = str(record.get(key) or "")
            if text:
                path = Path(text)
                if path.is_file():
                    return path
        return None

    def _default_image_filename(self, record: dict) -> str:
        url = str(record.get("url") or "")
        name = unquote(Path(urlparse(url).path).name) if url else ""
        name = re.sub(r'[\\/:*?"<>|\x00-\x1f]+', "_", name).strip(". ")
        valid_exts = (".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif", ".tif", ".tiff")
        if not name or Path(name).suffix.lower() not in valid_exts:
            source = self._record_image_path(record)
            ext = source.suffix.lower() if source is not None else ".jpg"
            if ext not in valid_exts:
                ext = ".png"
            name = f"image_{int(record.get('index', 0) or 0):05d}{ext}"
        return name

    def _set_copy_buttons(self, record: Optional[dict]) -> None:
        can_text = bool(record and record.get("status") == "成功" and record.get("text"))
        can_url = bool(record and record.get("url"))
        self.copy_text_btn.setEnabled(can_text)
        self.copy_url_btn.setEnabled(can_url)
        self.save_image_btn.setEnabled(self._record_image_path(record) is not None)

    def _begin_run_ui(self, *, busy_text: str, result_text: str) -> str:
        self._reset_preview_dir()
        preview_dir = self._preview_dir
        self._results = []
        self._item_records = {}
        self._gallery_cache = None
        self._url_total = 0
        self._fetch_done = False
        self._last_fetch = {}
        self._last_summary = {}
        self.tree.clear()
        self._update_empty_state()
        self._refresh_action_buttons()
        self._reset_export_state()
        self._set_copy_buttons(None)
        self._clear_preview()
        self.stats_label.setText(busy_text)
        self.progress.setValue(0)
        self.status_label.setText(busy_text)
        self.result_panel.set_status("busy", "提取中")
        self.result_panel.set_note("")
        self.result_panel.set_result(result_text)
        self.result_panel.set_details([])
        self.result_panel.set_hint("任务在后台线程执行，可点击“取消”停止；完成后选中记录可查看对应图片。")
        return preview_dir or ""

    def _run(self) -> None:
        if self._source_key() == "url_text":
            self._run_url_text()
            return
        cfg = self._prepare_config()
        if cfg is None:
            return
        self._save_config()
        self._current_source = "api"
        self.error_label.setVisible(False)
        preview_dir = self._begin_run_ui(busy_text="正在请求接口分页…",
                                         result_text="正在请求接口并解析图片 URL…")
        cancel_event = self.app.cancel_event

        def worker():
            def on_fetch(info):
                self.app.post(lambda i=info: self._on_fetch(i))

            def on_record(record):
                self.app.post(lambda rec=record: self._append_result(rec))

            return api_batch.run_api_batch(
                cfg, log=self.app.post_log, progress=self.app.post_progress,
                cancel_event=cancel_event, on_record=on_record, on_fetch=on_fetch,
                preview_dir=preview_dir,
            )

        self._set_running(True)
        ok = self.run_task("接口批量提取", worker, on_success=self._on_done,
                           on_error=self._on_error, cancelable=True)
        if not ok:
            self._set_running(False)

    def _run_url_text(self) -> None:
        self._set_error("")
        workers = int(self.url_workers_spin.value())
        timeout = float(self.url_timeout_spin.value())
        max_images = int(self.url_max_images_spin.value())
        if workers < 1 or workers > 16:
            message = "参数错误：并发数需为 1 到 16 之间的整数"
            self._set_error(message)
            self.toast(message, "error")
            return
        if timeout <= 0:
            message = "参数错误：超时时间需大于 0"
            self._set_error(message)
            self.toast(message, "error")
            return
        if max_images < 0:
            message = "参数错误：最大图片数量不能为负数"
            self._set_error(message)
            self.toast(message, "error")
            return
        urls = api_batch.parse_url_text(self.url_text.toPlainText())
        self._update_url_count()
        if not urls:
            message = "未识别到有效的图片 URL（需以 http:// 或 https:// 开头）"
            self._set_error(message)
            self.toast(message, "error")
            return
        self._save_config()
        self._current_source = "url_text"
        preview_dir = self._begin_run_ui(busy_text="正在下载 URL 图片并提取…",
                                         result_text=f"已识别 {len(urls)} 个图片 URL，正在下载并提取水印…")
        cancel_event = self.app.cancel_event
        download_with_headers = bool(self.url_dw_cb.isChecked())
        headers_text = self.headers_text.toPlainText() if download_with_headers else ""

        def worker():
            def on_fetch(info):
                self.app.post(lambda i=info: self._on_fetch(i))

            def on_record(record):
                self.app.post(lambda rec=record: self._append_result(rec))

            return api_batch.run_url_batch(
                urls, workers=workers, timeout=timeout, headers=headers_text,
                download_with_headers=download_with_headers, max_images=max_images,
                log=self.app.post_log, progress=self.app.post_progress,
                cancel_event=cancel_event, on_record=on_record, on_fetch=on_fetch,
                preview_dir=preview_dir,
            )

        self._set_running(True)
        ok = self.run_task("URL 文本提取", worker, on_success=self._on_done,
                           on_error=self._on_error, cancelable=True)
        if not ok:
            self._set_running(False)

    def _preview(self) -> None:
        cfg = self._prepare_config()
        if cfg is None:
            return
        self._save_config()
        self.progress.setValue(0)
        self.status_label.setText("正在请求起始页…")
        self.result_panel.set_status("busy", "解析中")
        self.result_panel.set_result("正在请求接口起始页并解析图片 URL…")
        self.result_panel.set_details([])
        self.result_panel.set_hint("预览只请求起始页，不会下载图片。")
        cancel_event = self.app.cancel_event

        def worker():
            return api_batch.preview_first_page(cfg, log=self.app.post_log, cancel_event=cancel_event)

        self._set_running(True)
        ok = self.run_task("解析接口第一页", worker, on_success=self._on_preview_done,
                           on_error=self._on_preview_error, cancelable=True)
        if not ok:
            self._set_running(False)

    # ------------------------------------------------------------------ 结果回调
    def _on_fetch(self, info: dict) -> None:
        self._fetch_done = True
        self._url_total = int(info.get("url_count", 0) or 0)
        is_url_text = self._current_source == "url_text" or info.get("source") == "url_text"
        self._update_stats()
        if is_url_text:
            self.status_label.setText(f"已解析 {self._url_total} 个 URL，开始下载并提取…")
            self.result_panel.set_result(f"已解析 {self._url_total} 个图片 URL，正在下载并提取水印…")
            return
        pages = info.get("pages_fetched", info.get("pages", 0))
        self.status_label.setText(f"已获取 {self._url_total} 个 URL（共 {pages} 页），开始下载并提取…")
        self.result_panel.set_result(f"已获取 {self._url_total} 个图片 URL，正在下载并提取水印…")
        for warning in info.get("warnings", []) or []:
            self.log(f"分页提示：{warning}")

    def _on_only_failed_toggled(self, checked: bool) -> None:
        if checked and self.only_success.isChecked():
            self.only_success.blockSignals(True)
            self.only_success.setChecked(False)
            self.only_success.blockSignals(False)
        self._refresh_results_view()

    def _on_only_success_toggled(self, checked: bool) -> None:
        if checked and self.only_failed.isChecked():
            self.only_failed.blockSignals(True)
            self.only_failed.setChecked(False)
            self.only_failed.blockSignals(False)
        self._refresh_results_view()

    def _record_passes_filter(self, record: dict) -> bool:
        status = record.get("status", "成功")
        if self.only_failed.isChecked():
            return status != "成功"
        if self.only_success.isChecked():
            return status == "成功"
        return True

    def _record_values(self, record: dict) -> list[str]:
        status = str(record.get("status", ""))
        detail = record.get("text") if status == "成功" else record.get("error", "")
        return [
            str(record.get("index", "")), status, str(detail or ""),
            str(record.get("url", "")), f"{record.get('elapsed_ms', 0)} ms",
        ]

    def _insert_record(self, record: dict) -> QTreeWidgetItem:
        item = QTreeWidgetItem(self._record_values(record))
        item.setData(0, Qt.ItemDataRole.UserRole, record)
        item.setToolTip(2, str(record.get("text") or record.get("error") or ""))
        item.setToolTip(3, str(record.get("url", "")))
        self.tree.addTopLevelItem(item)
        self._item_records[id(item)] = record
        self._gallery_cache = None
        return item

    def _append_result(self, record: dict) -> None:
        self._results.append(record)
        if self._record_passes_filter(record):
            item = self._insert_record(record)
            self.tree.scrollToItem(item)
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()

    def _refresh_results_view(self, *_args) -> None:
        self.tree.clear()
        self._item_records = {}
        self._gallery_cache = None
        for record in self._results:
            if self._record_passes_filter(record):
                self._insert_record(record)
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()
        if self.tree.topLevelItemCount() > 0:
            self.tree.setCurrentItem(self.tree.topLevelItem(0))
            self._on_select()
        else:
            self._set_copy_buttons(None)
            self._clear_preview()

    def _update_empty_state(self) -> None:
        has_items = self.tree.topLevelItemCount() > 0
        self.splitter.setMinimumHeight(600 if has_items else 450)
        if has_items:
            self.result_stack.setCurrentIndex(1)
            return
        self.result_stack.setCurrentIndex(0)
        if not self._results:
            if self._source_key() == "url_text":
                self.empty_label.setText("尚未执行 URL 提取\n\n粘贴图片 URL 文本后点击“开始提取”")
            else:
                self.empty_label.setText("尚未执行接口请求\n\n填写接口地址与字段路径后点击“开始请求并提取”")
        else:
            self.empty_label.setText("当前筛选条件下没有记录\n\n可取消勾选筛选条件查看全部结果")

    def _update_stats(self) -> None:
        is_url_text = self._current_source == "url_text"
        if not self._fetch_done and not self._results:
            if self.app.busy:
                self.stats_label.setText("正在下载并提取…" if is_url_text else "正在请求接口分页…")
            else:
                self.stats_label.setText("尚未开始")
            return
        success = sum(1 for r in self._results if r.get("status") == "成功")
        failed = sum(1 for r in self._results if r.get("status") == "失败")
        cancelled = sum(1 for r in self._results if r.get("status") == "已取消")
        prefix = "URL 文本" if is_url_text else "接口 URL"
        text = f"{prefix} {self._url_total} · 已处理 {len(self._results)} · 成功 {success} · 失败 {failed}"
        if cancelled:
            text += f" · 已取消 {cancelled}"
        self.stats_label.setText(text)

    def _refresh_action_buttons(self) -> None:
        enabled = bool(self._results)
        self.export_json_btn.setEnabled(enabled)
        self.export_csv_btn.setEnabled(enabled)
        self.save_all_images_btn.setEnabled(enabled)

    def _on_preview_done(self, preview: dict) -> None:
        self._set_running(False)
        urls = list(preview.get("urls") or [])
        page = preview.get("page", 1)
        item_count = int(preview.get("item_count", 0))
        raw_count = int(preview.get("raw_url_count", len(urls)))
        self.progress.setValue(100)
        self.status_label.setText(f"预览完成：第 {page} 页数据项 {item_count} 个，图片 URL {len(urls)} 个")
        preview_lines = [f"{idx}. {url}" for idx, url in enumerate(urls[:100], start=1)]
        if len(urls) > 100:
            preview_lines.append(f"… 还有 {len(urls) - 100} 个 URL 未显示")
        if urls:
            self.result_panel.set_status("success", "预览成功")
            self.result_panel.set_result("\n".join(preview_lines))
            self.result_panel.set_hint("确认 URL 与字段配置无误后，点击“开始请求并提取”下载图片并提取水印。")
        else:
            self.result_panel.set_status("warning", "未提取到 URL")
            self.result_panel.set_result(f"第 {page} 页未提取到任何图片 URL")
            self.result_panel.set_hint("请检查数据列表字段路径、图片 URL 字段、URL 分隔符以及接口返回结构。")
        self.result_panel.set_note(f"第 {page} 页 · 数据项 {item_count} · URL {len(urls)}（原始 {raw_count}）")
        self.result_panel.set_details([
            ("页码", str(page)), ("数据项数量", str(item_count)),
            ("提取 URL 数量", f"{len(urls)}（去重后，原始 {raw_count}）"),
        ])
        self.toast(f"第一页解析完成：提取到 {len(urls)} 个图片 URL", "success" if urls else "warning")

    def _on_preview_error(self, exc: Exception, tb: str) -> None:
        self._set_running(False)
        self.status_label.setText(f"预览失败：{exc}")
        self.progress.setValue(0)
        self.result_panel.set_status("error", "预览失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(str(exc))
        self.result_panel.set_details([])
        self.result_panel.set_hint("请检查接口地址、请求头、字段路径与网络连接；可展开高级设置确认请求体与分页参数。")
        self.log(f"接口第一页预览失败：{exc}\n{tb}")
        self.toast(f"预览失败：{exc}", "error")

    def _on_done(self, data: dict) -> None:
        self._set_running(False)
        self.progress.setValue(100)
        self._fetch_done = True
        self._results = sorted(list(data.get("results") or []), key=lambda r: int(r.get("index", 0)))
        self._url_total = len(data.get("urls") or [])
        self._last_fetch = dict(data.get("fetch") or {})
        self._last_summary = dict(data.get("summary") or {})
        self._refresh_results_view()

        summary = self._last_summary
        fetch = self._last_fetch
        is_url_text = self._current_source == "url_text" or fetch.get("source") == "url_text"
        source_label = "URL 文本提取" if is_url_text else "接口批量提取"
        pages = int(fetch.get("pages_fetched", summary.get("pages", 0)) or 0)
        stop_reason = fetch.get("stop_reason", "")
        cancelled = bool(data.get("cancelled"))
        elapsed_ms = int(data.get("elapsed_ms", 0) or 0)
        success = int(summary.get("success", 0) or 0)
        failed = int(summary.get("failed", 0) or 0)
        cancelled_count = int(summary.get("cancelled", 0) or 0)
        stop_labels = {
            "single": "不分页（仅请求一页）", "empty": "空数据页", "repeated": "重复页（URL 均已出现）",
            "total_pages": "达到总页数", "total_count": "达到总记录数", "has_more": "接口返回无更多下一页",
            "max_pages": "达到最大页数限制", "max_images": "达到最大图片数量限制",
            "http_end": "接口返回分页结束状态", "cancelled": "任务已取消",
        }
        if is_url_text:
            details = [
                ("数据来源", "URL 文本"), ("图片 URL 数量", str(self._url_total)),
                ("处理结果", f"成功 {success} / 失败 {failed}" + (f" / 已取消 {cancelled_count}" if cancelled_count else "")),
                ("总耗时", f"{elapsed_ms} ms"),
            ]
        else:
            details = [
                ("接口页数", str(pages)), ("图片 URL 数量", str(self._url_total)),
                ("处理结果", f"成功 {success} / 失败 {failed}" + (f" / 已取消 {cancelled_count}" if cancelled_count else "")),
                ("停止原因", stop_labels.get(stop_reason, stop_reason or "—")),
                ("总耗时", f"{elapsed_ms} ms"),
            ]
            warnings = fetch.get("warnings") or []
            if warnings:
                details.append(("分页提示", "；".join(str(w) for w in warnings)))
            if fetch.get("truncated"):
                details.append(("注意", "结果可能被页数/图片数量限制截断"))

        if not self._url_total:
            self.status_label.setText("未提取到图片 URL")
            self.result_panel.set_status("warning", "未提取到 URL")
            if is_url_text:
                self.result_panel.set_note("URL 文本")
                self.result_panel.set_result("URL 文本中未识别到任何图片 URL")
                self.result_panel.set_details(details)
                self.result_panel.set_hint("请粘贴以 http:// 或 https:// 开头的图片链接，每个链接一行或直接用包含链接的文本粘贴。")
                self.toast("未识别到任何图片 URL，请检查 URL 文本", "warning")
                self.log("URL 文本提取结束：未识别到图片 URL")
            else:
                self.result_panel.set_note(f"共请求 {pages} 页")
                self.result_panel.set_result("接口响应中未提取到任何图片 URL")
                self.result_panel.set_details(details)
                self.result_panel.set_hint("请检查数据列表字段路径、图片 URL 字段与 URL 分隔符；可先用“解析第一页预览”验证字段配置。")
                self.toast("未提取到任何图片 URL，请检查字段路径与分隔符", "warning")
                self.log(f"接口批量提取结束：未提取到图片 URL（共请求 {pages} 页）")
            return

        if cancelled:
            self.status_label.setText(f"已取消：已处理 {len(self._results)}/{self._url_total}")
            self.result_panel.set_status("warning", "任务已取消")
            self.result_panel.set_note(f"已处理 {len(self._results)}/{self._url_total}")
            self.result_panel.set_result(f"任务已取消：已处理 {len(self._results)}/{self._url_total} 张图片")
            self.result_panel.set_details(details)
            self.result_panel.set_hint("已保留取消前完成的结果，可导出 JSON/CSV。")
            self.toast(f"{source_label}已取消：已处理 {len(self._results)}/{self._url_total}", "warning")
            self.log(f"{source_label}已取消：已处理 {len(self._results)}/{self._url_total}")
            return

        self.status_label.setText(f"完成：成功 {success} / 失败 {failed}")
        kind = "success" if failed == 0 else "warning"
        title = "全部提取成功" if failed == 0 else "提取完成，部分失败"
        self.result_panel.set_status(kind, title)
        self.result_panel.set_note(f"成功 {success} / 失败 {failed} · {elapsed_ms} ms")
        first_line = (f"共解析 {self._url_total} 个图片 URL（来自 URL 文本）" if is_url_text
                      else f"共获取 {self._url_total} 个图片 URL（请求 {pages} 页）")
        summary_lines = [
            first_line,
            f"提取成功 {success} 个，失败 {failed} 个" + (f"，已取消 {cancelled_count} 个" if cancelled_count else ""),
            f"总耗时 {elapsed_ms} ms",
        ]
        if self._results:
            self.result_panel.set_result("\n".join(summary_lines))
            self.result_panel.set_details(details)
            if self.tree.topLevelItemCount() > 0:
                self.tree.setCurrentItem(self.tree.topLevelItem(0))
                self._on_select()
                self.result_panel.set_hint("在左侧列表选择记录查看完整水印文本、算法、置信度与错误详情；可复制或导出。")
            else:
                self.result_panel.set_hint("当前筛选条件下没有记录，可取消勾选筛选条件查看全部结果。")
        else:
            self.result_panel.set_result("\n".join(summary_lines))
            self.result_panel.set_details(details)
        self.toast(f"{source_label}完成：成功 {success} / 失败 {failed}", kind)
        self.log(f"{source_label}完成：URL {self._url_total}，成功 {success}，失败 {failed}，耗时 {elapsed_ms} ms")

    def _on_error(self, exc: Exception, tb: str) -> None:
        self._set_running(False)
        self._fetch_done = True
        self.status_label.setText(f"任务失败：{exc}")
        self.progress.setValue(0)
        self._update_stats()
        self.result_panel.set_status("error", "任务失败")
        self.result_panel.set_note("")
        self.result_panel.set_result(str(exc))
        self.result_panel.set_details([])
        if self._current_source == "url_text":
            self.result_panel.set_hint("请检查 URL 是否可访问、网络连接是否正常；可调整并发与超时后重试，或确认请求头是否必需。")
            self.log(f"URL 文本提取失败：{exc}\n{tb}")
            self.toast(f"URL 文本提取失败：{exc}", "error")
        else:
            self.result_panel.set_hint("请检查接口地址、请求头、字段路径与网络连接；可先用“解析第一页预览”排查。")
            self.log(f"接口批量提取失败：{exc}\n{tb}")
            self.toast(f"接口批量提取失败：{exc}", "error")

    def _clear_results(self) -> None:
        if self.app.busy:
            self.toast("任务正在运行，请等待完成或先取消", "warning")
            return
        self._cleanup_preview_dir()
        self._results = []
        self._item_records = {}
        self._gallery_cache = None
        self._url_total = 0
        self._fetch_done = False
        self._last_fetch = {}
        self._last_summary = {}
        self.tree.clear()
        self._set_copy_buttons(None)
        self._clear_preview()
        self._reset_export_state()
        self.result_panel.set_status("idle", "就绪")
        self.result_panel.set_note("")
        self.result_panel.set_result("")
        self.result_panel.set_details([])
        self.result_panel.set_hint("在左侧列表选择一条记录，可查看对应图片与完整水印文本、算法、置信度与错误详情。")
        self.progress.setValue(0)
        self.status_label.setText("就绪")
        self._update_empty_state()
        self._update_stats()
        self._refresh_action_buttons()

    # ------------------------------------------------------------------ 选中与复制
    def _selected_record(self) -> Optional[dict]:
        item = self.tree.currentItem()
        if item is None:
            selected = self.tree.selectedItems()
            item = selected[0] if selected else None
        if item is None:
            return None
        rec = item.data(0, Qt.ItemDataRole.UserRole)
        return rec if isinstance(rec, dict) else None

    def _visible_records(self) -> list[tuple[QTreeWidgetItem, dict]]:
        records: list[tuple[QTreeWidgetItem, dict]] = []
        for i in range(self.tree.topLevelItemCount()):
            item = self.tree.topLevelItem(i)
            if item is None:
                continue
            rec = self._item_records.get(id(item))
            if not isinstance(rec, dict):
                rec = item.data(0, Qt.ItemDataRole.UserRole)
            if isinstance(rec, dict):
                records.append((item, rec))
        return records

    def _select_record(self, record: dict) -> None:
        for item, rec in self._visible_records():
            if rec is record:
                self.tree.setCurrentItem(item)
                self.tree.scrollToItem(item)
                self._on_select()
                return

    def _record_gallery(self) -> list[tuple[Path, dict, QTreeWidgetItem]]:
        if self._gallery_cache is None:
            gallery: list[tuple[Path, dict, QTreeWidgetItem]] = []
            for item, rec in self._visible_records():
                p_text = str(rec.get("download_path") or rec.get("preview_path") or "")
                p = Path(p_text) if p_text else None
                if p is not None and p.is_file():
                    gallery.append((p, rec, item))
            self._gallery_cache = gallery
        return self._gallery_cache

    def _viewer_gallery_data(self) -> tuple[list[Path], int, list[str], Any]:
        """大图查看器实时取数：接口批量下载完成时同步新增图片与标题。"""
        self._gallery_cache = None
        gallery = self._record_gallery()
        images = [path for path, _rec, _item in gallery]
        titles = []
        for _path, rec, _item in gallery:
            url = str(rec.get("url") or "")
            tail = url.split("?")[0].rsplit("/", 1)[-1] or url
            titles.append(f"#{rec.get('index', '')} {rec.get('status', '')} · {tail}")
        current_item = self.tree.currentItem()
        current = next((i for i, (_path, _rec, item) in enumerate(gallery) if item is current_item), 0)

        def on_change(idx: int) -> None:
            self._gallery_cache = None
            fresh = self._record_gallery()
            if 0 <= idx < len(fresh):
                self._select_record(fresh[idx][1])

        return images, current, titles, on_change

    def _update_record_preview(self, record: dict) -> None:
        path_text = str(record.get("preview_path") or "")
        path = Path(path_text) if path_text else None
        if path is not None and path.is_file():
            self.result_preview.set_image(path)
            parts = [f"原图 {record.get('width', 0)} × {record.get('height', 0)} 像素"]
            if record.get("size_bytes"):
                parts.append(format_bytes(int(record.get("size_bytes", 0) or 0)))
            if record.get("status") == "成功":
                parts.append("水印已识别")
            self.preview_info_label.setText(" · ".join(parts))
            gallery = self._record_gallery()
            images = [p for p, _rec, _item in gallery]
            titles = []
            for _p, rec, _item in gallery:
                url = str(rec.get("url") or "")
                tail = url.split("?")[0].rsplit("/", 1)[-1] or url
                titles.append(f"#{rec.get('index', '')} {rec.get('status', '')} · {tail}")
            current_item = self.tree.currentItem()
            current = next((i for i, (_p, _rec, item) in enumerate(gallery) if item is current_item), 0)
            self.result_preview.set_gallery(
                images, current, titles,
                lambda idx: self._select_record(gallery[idx][1]) if 0 <= idx < len(gallery) else None,
                provider=self._viewer_gallery_data,
            )
        else:
            if record.get("status") == "失败" and not record.get("width"):
                message = "图片未下载成功，暂无预览"
            else:
                message = "该记录暂无本地图片预览"
            self._clear_preview(message)

    def _on_select(self, *_args) -> None:
        record = self._selected_record()
        if not record:
            return
        self._update_record_preview(record)
        self._set_copy_buttons(record)
        status = str(record.get("status", ""))
        if status == "成功":
            self.result_panel.set_status("success", "提取成功")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("text", "")))
            algorithm = record.get("algorithm")
            algorithm_name = record.get("algorithm_name", "")
            details = [
                ("算法", f"{algorithm_name} (algorithm={algorithm})" if algorithm is not None else algorithm_name),
                ("置信度", f"{float(record.get('confidence', 0.0) or 0.0):.4f}"),
                ("扩展帧", "是" if record.get("extended") else "否"),
                ("尺寸", f"{record.get('width', 0)}×{record.get('height', 0)}"),
                ("下载大小", format_bytes(int(record.get("size_bytes", 0) or 0))),
                ("耗时", f"{record.get('elapsed_ms', 0)} ms"),
            ]
            self.result_panel.set_hint("可点击“复制水印”只复制识别文本，或点击“复制完整结果”；顶部“复制 URL”可复制图片地址。")
        elif status == "已取消":
            self.result_panel.set_status("warning", "已取消")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("error", "任务已取消")))
            details = [("图片 URL", str(record.get("url", ""))), ("耗时", f"{record.get('elapsed_ms', 0)} ms")]
            self.result_panel.set_hint("该图片未完成处理，可重新运行任务。")
        else:
            self.result_panel.set_status("error", "提取失败")
            self.result_panel.set_note(f"{record.get('elapsed_ms', 0)} ms")
            self.result_panel.set_result(str(record.get("error", "未知错误")))
            details = [("图片 URL", str(record.get("url", "")))]
            if record.get("width"):
                details.append(("尺寸", f"{record.get('width', 0)}×{record.get('height', 0)}"))
            if record.get("size_bytes"):
                details.append(("下载大小", format_bytes(int(record.get("size_bytes", 0) or 0))))
            details.append(("耗时", f"{record.get('elapsed_ms', 0)} ms"))
            self.result_panel.set_hint("请检查图片是否可访问、是否包含 QcoreScanKit 水印，或稍后重试。")
        self.result_panel.set_details(details)

    def _save_selected_image(self) -> None:
        record = self._selected_record()
        source = self._record_image_path(record)
        if record is None or source is None:
            self.toast("请先选择一条带本地图片的记录", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("image_save") or ""
        if not initial_dir:
            initial_dir = str(self.config.get("default_output_dir", "") or "") or str(source.parent)
        default_name = self._default_image_filename(record)
        path, _ = QFileDialog.getSaveFileName(
            self, "保存图片到本地", str(Path(initial_dir) / default_name),
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff);;所有文件 (*)")
        if not path:
            return
        try:
            saved = save_image_to_path(source, path)
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(saved).parent, "image_save")
            self.log(f"接口批量图片已保存：{saved}")
            self.toast(f"图片已保存：{Path(saved).name}", "success")
        except Exception as exc:  # noqa: BLE001
            self.log(f"保存接口批量图片失败：{exc}")
            self.toast(f"保存失败：{exc}", "error")

    def _save_all_images(self) -> None:
        targets: list[tuple[Path, dict]] = []
        for record in self._results:
            source = self._record_image_path(record)
            if source is not None:
                targets.append((source, record))
        if not targets:
            self.toast("当前没有可保存的图片", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("image_save") or ""
        if not initial_dir:
            initial_dir = str(self.config.get("default_output_dir", "") or "") or str(Path.home())
        folder = QFileDialog.getExistingDirectory(self, "选择图片保存目录", initial_dir)
        if not folder:
            return
        out_dir = Path(folder).expanduser()
        saved_count = 0
        failed: list[str] = []
        used: set[str] = set()
        for source, record in targets:
            name = self._default_image_filename(record)
            candidate = out_dir / name
            dedupe = 2
            while str(candidate.resolve()) in used or candidate.exists():
                candidate = out_dir / f"{Path(name).stem}_{dedupe}{Path(name).suffix}"
                dedupe += 1
            used.add(str(candidate.resolve()))
            try:
                save_image_to_path(source, candidate)
                saved_count += 1
            except Exception as exc:  # noqa: BLE001
                failed.append(f"{name}: {exc}")
        if hasattr(self.config, "push_recent_dir"):
            self.config.push_recent_dir(out_dir, "image_save")
        if failed:
            self.log(f"批量保存接口图片完成：成功 {saved_count}，失败 {len(failed)}；{'; '.join(failed[:5])}")
            self.toast(f"已保存 {saved_count} 张，失败 {len(failed)} 张", "warning")
        else:
            self.log(f"批量保存接口图片完成：共 {saved_count} 张，目录：{out_dir}")
            self.toast(f"已保存 {saved_count} 张图片到 {out_dir.name or out_dir}", "success")

    def _copy_selected_text(self) -> None:
        record = self._selected_record()
        if not record:
            self.toast("请先选择一条提取结果", "warning")
            return
        if record.get("status") != "成功":
            self.toast("当前记录没有成功识别的水印文本", "warning")
            return
        text = str(record.get("text", "") or "")
        if not text:
            self.toast("当前记录水印文本为空", "warning")
            return
        copy_to_clipboard(self, text)
        self.toast(f"已复制水印文本（{len(text)} 字）", "success")

    def _copy_selected_url(self) -> None:
        record = self._selected_record()
        if not record or not record.get("url"):
            self.toast("请先选择一条带图片 URL 的记录", "warning")
            return
        copy_to_clipboard(self, str(record.get("url", "")))
        self.toast("已复制图片 URL", "success")

    def _on_double_click(self, item: QTreeWidgetItem, _column: int) -> None:
        rec = item.data(0, Qt.ItemDataRole.UserRole) if item is not None else None
        if not isinstance(rec, dict):
            return
        value = rec.get("text") if rec.get("status") == "成功" else rec.get("url", "")
        if value:
            copy_to_clipboard(self, str(value))
            self.toast("已复制", "success")

    def _copy_all_texts(self) -> None:
        lines = []
        for record in self._results:
            if record.get("status") == "成功":
                lines.append(f"{record.get('index', '')}\t{record.get('url', '')}\t{record.get('text', '')}")
        if not lines:
            self.toast("暂无成功提取的水印文本可复制", "warning")
            return
        copy_to_clipboard(self, "\n".join(lines))
        self.toast(f"已复制 {len(lines)} 条水印文本", "success")

    # ------------------------------------------------------------------ 导出
    def _export(self, fmt: str) -> None:
        if not self._results:
            self.toast("暂无提取结果可导出", "warning")
            return
        is_url_text = self._current_source == "url_text" or self._last_fetch.get("source") == "url_text"
        default = f"{'url_text' if is_url_text else 'api_batch'}_results.{fmt}"
        filetypes = "JSON (*.json)" if fmt == "json" else "CSV (*.csv)"
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("api_export") or ""
        initial_dir = initial or str(self.config.get("default_output_dir", "") or "") or str(Path.home())
        title_prefix = "URL 文本" if is_url_text else "接口"
        path, _ = QFileDialog.getSaveFileName(self, f"导出{title_prefix}提取结果 {fmt.upper()}",
                                              str(Path(initial_dir) / default), filetypes)
        if not path:
            return
        if not Path(path).suffix:
            path += "." + fmt
        try:
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "api_export")
                self._save_config()
            self._export_to_path(path, fmt, reveal=False)
        except Exception as exc:  # noqa: BLE001
            self.log(f"导出接口提取结果失败：{exc}")
            self.toast(f"导出失败：{exc}", "error")

    def _export_to_path(self, path: str, fmt: str, reveal: bool = True) -> str:
        target = Path(path).expanduser().resolve()
        target.parent.mkdir(parents=True, exist_ok=True)
        if fmt == "json":
            public_results = [{k: v for k, v in record.items() if k not in ("preview_path", "download_path")}
                              for record in self._results]
            payload = {"summary": self._last_summary, "fetch": self._last_fetch, "results": public_results}
            target.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        else:
            keys = ["index", "status", "url", "text", "algorithm", "algorithm_name", "extended",
                    "confidence", "frame_bits", "block_count", "width", "height", "size_bytes",
                    "elapsed_ms", "error"]
            with open(target, "w", newline="", encoding="utf-8-sig") as fh:
                writer = csv.DictWriter(fh, fieldnames=keys, extrasaction="ignore")
                writer.writeheader()
                for row in self._results:
                    writer.writerow(row)
        self._last_export_path = str(target)
        self.export_path_label.setText(_middle_ellipsis(str(target), 68))
        self.export_path_label.setToolTip(str(target))
        self.open_export_btn.setEnabled(True)
        self.reveal_export_btn.setEnabled(True)
        source_label = "URL 文本" if self._current_source == "url_text" else "接口"
        self.log(f"{source_label}提取结果已导出：{target}")
        self.toast(f"已导出：{target.name}", "success")
        if reveal:
            open_path_external(target.parent)
        return str(target)

    def _open_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", "warning")
            return
        target = Path(self._last_export_path)
        if not target.exists():
            self.toast(f"导出文件不存在：{target}", "error")
            return
        open_path_external(target)

    def _reveal_export_file(self) -> None:
        if not self._last_export_path:
            self.toast("尚未导出文件", "warning")
            return
        target = Path(self._last_export_path)
        if not target.exists():
            self.toast(f"导出文件不存在：{target}", "error")
            return
        open_path_external(target.parent)
