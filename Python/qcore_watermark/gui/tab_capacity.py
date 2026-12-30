"""容量与 JSON 裁剪页签（PySide6）：容量查询、上传元数据构造、紧凑 JSON 与按容量自动裁剪。"""

from __future__ import annotations

import json
import secrets
from datetime import datetime
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (
    QCheckBox, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QLineEdit, QPlainTextEdit,
    QVBoxLayout, QWidget,
)

from .. import blind, watermark
from .common import (
    BaseTab, Card, copy_to_clipboard, make_button, make_label, make_scroll_body,
    make_text_edit, parse_int, set_active,
)

SAMPLE_METADATA = {
    "schema": "qcore.watermark",
    "version": 1,
    "traceId": "202612260001",
    "uploadTime": "2026-12-26T12:00:00+08:00",
    "folder": "uploads/2026/12",
    "app": "QcoreScanKitDemo",
    "companyCode": "QC01",
    "companyId": "1001",
    "userId": "u_10001",
    "userName": "demo",
    "device": "iPhone",
    "note": "可删除的扩展字段",
}


class CapacityTab(BaseTab):
    title = "容量与 JSON"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._last_capacity_bytes: Optional[int] = None
        self._query_job: Optional[QTimer] = None
        self._narrow_layout: Optional[bool] = None
        self._build_ui()
        self._apply_responsive_layout(self.width())
        self._sync_capacity_entry()
        self._query_capacity()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.addWidget(make_label("容量查询与元数据 JSON 裁剪", "title"))
        sub = make_label("按图片像素尺寸实时计算可嵌入容量，并支持把上传元数据规范化为紧凑 JSON、按容量逐项裁剪。", "hint")
        sub.setWordWrap(True)
        body.addWidget(sub)

        self.cards_grid = QGridLayout()
        self.cards_grid.setHorizontalSpacing(12)
        self.cards_grid.setVerticalSpacing(10)
        body.addLayout(self.cards_grid)
        left_card = Card("图片容量查询")
        right_card = Card("上传元数据 JSON 与裁剪")
        self.left_card = left_card
        self.right_card = right_card
        self._apply_responsive_layout(self.width())

        # 左：容量查询
        row = QHBoxLayout()
        row.addWidget(make_label("宽", "muted"))
        self.width_edit = QLineEdit("600")
        self.width_edit.setFixedWidth(64)
        self.width_edit.textChanged.connect(self._schedule_query)
        row.addWidget(self.width_edit)
        row.addWidget(make_label("高", "muted"))
        self.height_edit = QLineEdit("600")
        self.height_edit.setFixedWidth(64)
        self.height_edit.textChanged.connect(self._schedule_query)
        row.addWidget(self.height_edit)
        self.query_btn = make_button("计算", "primary", self._query_capacity)
        row.addWidget(self.query_btn)
        self.fill_size_btn = make_button("读取图片尺寸", "secondary", self._fill_from_image)
        row.addWidget(self.fill_size_btn)
        row.addStretch(1)
        left_card.body.addLayout(row)

        left_card.body.addWidget(make_label("常用尺寸", "muted"))
        preset_grid = QGridLayout()
        preset_grid.setHorizontalSpacing(6)
        preset_grid.setVerticalSpacing(4)
        for idx, (text, w, h) in enumerate((
            ("640×480", 640, 480), ("1080×1920", 1080, 1920),
            ("1200×1200", 1200, 1200), ("2000×2000", 2000, 2000),
            ("4000×3000", 4000, 3000), ("4800万像素", 8000, 6000),
        )):
            btn = make_button(text, "secondary", lambda a=w, b=h: self._set_size(a, b))
            preset_grid.addWidget(btn, idx // 3, idx % 3)
        left_card.body.addLayout(preset_grid)

        self.capacity_text = make_text_edit("点击“计算”查看容量", readonly=True)
        self.capacity_text.setMinimumHeight(230)
        self.capacity_text.setMaximumHeight(310)
        left_card.body.addWidget(self.capacity_text, 1)

        usage_row = QHBoxLayout()
        usage_row.addWidget(make_label("待检查文本", "muted"))
        self.usage_edit = QLineEdit("")
        self.usage_edit.setPlaceholderText("输入要嵌入的水印文本或 JSON，实时检查 UTF-8 字节占用")
        self.usage_edit.textChanged.connect(self._update_usage)
        usage_row.addWidget(self.usage_edit, 1)
        self.go_generate_btn = make_button("去生成水印", "primary", self._go_generate)
        usage_row.addWidget(self.go_generate_btn)
        left_card.body.addLayout(usage_row)
        self.usage_label = QLabel("")
        self.usage_label.setObjectName("muted")
        self.usage_label.setWordWrap(True)
        self.usage_label.setFixedHeight(46)
        self.usage_label.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
        left_card.body.addWidget(self.usage_label)

        # 右：元数据
        tools = QHBoxLayout()
        self.sample_btn = make_button("填入示例", "secondary", self._fill_sample)
        self.refresh_btn = make_button("刷新时间 / traceId", "secondary", self._refresh_upload_fields)
        self.format_btn = make_button("格式化 JSON", "secondary", self._format_json)
        tools.addWidget(self.sample_btn)
        tools.addWidget(self.refresh_btn)
        tools.addWidget(self.format_btn)
        tools.addStretch(1)
        right_card.body.addLayout(tools)
        self.metadata_text = make_text_edit("输入上传元数据 JSON…")
        self.metadata_text.setMinimumHeight(200)
        self.metadata_text.setMaximumHeight(280)
        self.metadata_text.setPlainText(json.dumps(self._fresh_metadata(), ensure_ascii=False, indent=2))
        right_card.body.addWidget(self.metadata_text, 1)

        opt_row = QHBoxLayout()
        self.use_capacity = QCheckBox("使用左侧计算出的容量")
        self.use_capacity.setChecked(True)
        self.use_capacity.toggled.connect(self._sync_capacity_entry)
        opt_row.addWidget(self.use_capacity)
        opt_row.addSpacing(10)
        self.capacity_bytes_label = make_label("容量（字节）", "muted")
        opt_row.addWidget(self.capacity_bytes_label)
        self.capacity_bytes_edit = QLineEdit("120")
        self.capacity_bytes_edit.setFixedWidth(84)
        opt_row.addWidget(self.capacity_bytes_edit)
        opt_row.addStretch(1)
        right_card.body.addLayout(opt_row)
        drop_hint = make_label("丢弃顺序（逗号分隔，按顺序逐项删除次要字段，可留空使用默认顺序）", "muted")
        drop_hint.setWordWrap(True)
        right_card.body.addWidget(drop_hint)
        self.drop_order_edit = QLineEdit(", ".join(watermark.DEFAULT_FIELD_DROP_ORDER))
        right_card.body.addWidget(self.drop_order_edit)
        act = QHBoxLayout()
        self.fit_btn = make_button("紧凑化并按容量裁剪", "primary", self._fit_metadata)
        self.compact_btn = make_button("仅紧凑化不裁剪", "secondary", self._compact_only)
        self.copy_result_btn = make_button("复制结果", "secondary", self._copy_result)
        self.save_result_btn = make_button("保存结果…", "secondary", self._save_result)
        for b in (self.fit_btn, self.compact_btn, self.copy_result_btn, self.save_result_btn):
            act.addWidget(b)
        act.addStretch(1)
        right_card.body.addLayout(act)

        # 结果
        result_card = Card("处理结果")
        self.result_info_label = make_label("尚未处理", "section")
        self.result_info_label.setWordWrap(True)
        result_card.body.addWidget(self.result_info_label)
        self.result_text = make_text_edit("", readonly=True)
        self.result_text.setMinimumHeight(130)
        self.result_text.setMaximumHeight(200)
        result_card.body.addWidget(self.result_text)
        body.addWidget(result_card)
        body.addStretch(1)

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        if hasattr(self, "cards_grid"):
            self._apply_responsive_layout(event.size().width())

    def _apply_responsive_layout(self, width: int) -> None:
        """窄窗口时上下堆叠两张卡片，避免右侧元数据卡片被裁切。"""
        if not hasattr(self, "cards_grid"):
            return
        narrow = width < 1000
        if self._narrow_layout == narrow:
            return
        self._narrow_layout = narrow
        grid = self.cards_grid
        grid.removeWidget(self.left_card)
        grid.removeWidget(self.right_card)
        if narrow:
            grid.addWidget(self.left_card, 0, 0)
            grid.addWidget(self.right_card, 1, 0)
            grid.setColumnStretch(0, 1)
            grid.setColumnStretch(1, 0)
        else:
            grid.addWidget(self.left_card, 0, 0)
            grid.addWidget(self.right_card, 0, 1)
            grid.setColumnStretch(0, 1)
            grid.setColumnStretch(1, 1)

    # ------------------------------------------------------------------ 容量
    def _schedule_query(self, *_args) -> None:
        if self._query_job is not None:
            self._query_job.stop()
        self._query_job = QTimer(self)
        self._query_job.setSingleShot(True)
        self._query_job.timeout.connect(self._query_capacity)
        self._query_job.start(120)

    def _set_size(self, w: int, h: int) -> None:
        self.width_edit.setText(str(w))
        self.height_edit.setText(str(h))
        self._query_capacity()

    def _fill_from_image(self) -> None:
        initial = self.config.recent_dir("image") or str(Path.home())
        path, _ = QFileDialog.getOpenFileName(
            self, "选择图片读取尺寸", initial,
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.heic);;所有文件 (*)")
        if not path:
            return
        try:
            with Image.open(path) as img:
                self.width_edit.setText(str(img.width))
                self.height_edit.setText(str(img.height))
            self._query_capacity()
            self.config.push_recent_dir(Path(path).parent, "image")
            self.toast(f"已读取尺寸：{self.width_edit.text()}×{self.height_edit.text()}", "success")
        except Exception as exc:  # noqa: BLE001
            self.usage_label.setText(f"读取失败：{exc}")
            self.toast(f"读取失败：{exc}", "error")

    def _query_capacity(self) -> None:
        try:
            w = parse_int(self.width_edit.text(), "宽度")
            h = parse_int(self.height_edit.text(), "高度")
            if w <= 0 or h <= 0:
                raise ValueError("宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self.capacity_text.setPlainText(f"参数错误：{exc}")
            self._last_capacity_bytes = None
            self._update_usage()
            return
        ext_max = watermark.extended_max_payload_bytes(w, h)
        rec = watermark.recommended_payload_capacity(w, h)
        blocks = blind._block_count_for_size(w, h)  # noqa: SLF001
        free_bits = max(blocks - 1, 0)
        lines = [
            f"图片尺寸：{w} × {h}（{w * h:,} 像素）",
            "",
            f"• 标准 DCT 水印：最大 {watermark.MAX_PAYLOAD_BYTES} 字节（legacy 帧 {watermark.LEGACY_MAX_PAYLOAD_BYTES} 字节）",
            f"• 核心重复帧（抗攻击固定帧）：最大 {watermark.CORE_ROBUST_MAX_PAYLOAD_BYTES} 字节（CORE_MAX_PAYLOAD_BYTES={watermark.CORE_MAX_PAYLOAD_BYTES}）",
            f"• 扩展盲水印最大载荷：{ext_max} 字节（上限 {watermark.EXTENDED_MAX_PAYLOAD_LIMIT} 字节）",
            f"• 推荐安全容量：{rec} 字节",
            f"• 是否支持盲水印分块：分块数 {blocks}（固定帧需 ≥256 块/256-bit 或 ≥512 块/512-bit）",
            f"  256-bit 帧：{'支持' if blocks >= blind.BLIND_LEGACY_FRAME_BITS else '不支持'}   "
            f"512-bit 帧：{'支持' if blocks >= blind.BLIND_FRAME_BITS else '不支持'}",
            f"• 自由水印最大比特数：{free_bits} 比特（约 {free_bits // 8} 字节）",
            "",
            "说明：扩展嵌入按像素尺寸计算容量；不裁剪、不缩放，小图可把容量设置为较小值并配合 JSON 裁剪。",
        ]
        self.capacity_text.setPlainText("\n".join(lines))
        if rec > 0:
            self._last_capacity_bytes = int(rec)
            if self.use_capacity.isChecked():
                self.capacity_bytes_edit.setText(str(self._last_capacity_bytes))
        self._update_usage()

    def _update_usage(self, *_args) -> None:
        if not hasattr(self, "usage_label"):
            return
        text = self.usage_edit.text()
        size = len(text.encode("utf-8"))
        cap = self._last_capacity_bytes
        if cap is None:
            self.usage_label.setText(f"当前文本：{size} 字节（UTF-8）")
            return
        remain = cap - size
        if size == 0:
            self.usage_label.setText(f"当前文本：0 字节（UTF-8）；推荐容量：{cap} 字节")
        elif remain >= 0:
            self.usage_label.setText(f"当前文本：{size} 字节（UTF-8）；推荐容量：{cap} 字节；剩余：{remain} 字节")
        else:
            self.usage_label.setText(f"当前文本：{size} 字节（UTF-8）；超过推荐容量 {cap} 字节（超出 {-remain} 字节），请缩短文本或使用更大图片")

    def _go_generate(self) -> None:
        try:
            w = parse_int(self.width_edit.text(), "宽度")
            h = parse_int(self.height_edit.text(), "高度")
            if w <= 0 or h <= 0:
                raise ValueError("宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"参数错误：{exc}", "error")
            return
        gen = self.app.tab_widgets.get("generate")
        if gen is None:
            return
        payload = self.usage_edit.text() or self.result_text.toPlainText().strip()
        if payload and hasattr(gen, "payload_text"):
            gen.payload_text.setPlainText(payload)
        if hasattr(gen, "blank_radio"):
            gen.blank_radio.setChecked(True)
        if hasattr(gen, "_sync_source"):
            gen._sync_source()
        if hasattr(gen, "width_spin"):
            gen.width_spin.blockSignals(True)
            gen.width_spin.setValue(w)
            gen.width_spin.blockSignals(False)
        if hasattr(gen, "height_spin"):
            gen.height_spin.blockSignals(True)
            gen.height_spin.setValue(h)
            gen.height_spin.blockSignals(False)
        if hasattr(gen, "size_preset"):
            preset = f"{w} x {h}"
            idx = gen.size_preset.findText(preset)
            gen.size_preset.blockSignals(True)
            if idx >= 0:
                gen.size_preset.setCurrentIndex(idx)
            else:
                gen.size_preset.setCurrentText("自定义")
            gen.size_preset.blockSignals(False)
        if hasattr(gen, "algorithm"):
            gen.algorithm.setCurrentIndex(0)
        if hasattr(gen, "_update_capacity"):
            gen._update_capacity()
        self.app._select_tab("generate")
        self.toast("已带入尺寸与载荷，可直接点击“生成并保存”", "success")
        self.log(f"已把容量参数 {w}×{h} 与载荷带入生成页")

    def _sync_capacity_entry(self, *_args) -> None:
        if self.use_capacity.isChecked() and self._last_capacity_bytes:
            self.capacity_bytes_edit.setText(str(self._last_capacity_bytes))
        manual = not self.use_capacity.isChecked()
        set_active(self.capacity_bytes_label, manual)
        set_active(self.capacity_bytes_edit, manual)
        self._update_usage()

    # ------------------------------------------------------------------ 元数据
    def _fresh_metadata(self) -> dict:
        data = dict(SAMPLE_METADATA)
        now = datetime.now().astimezone()
        data["uploadTime"] = now.isoformat(timespec="seconds")
        data["traceId"] = now.strftime("%Y%m%d%H%M%S") + secrets.token_hex(3)
        return data

    def _fill_sample(self) -> None:
        self.metadata_text.setPlainText(json.dumps(self._fresh_metadata(), ensure_ascii=False, indent=2))

    def _refresh_upload_fields(self) -> None:
        try:
            data = self._read_metadata()
        except Exception as exc:  # noqa: BLE001
            self._show_error("JSON 解析失败", str(exc))
            return
        now = datetime.now().astimezone()
        data["uploadTime"] = now.isoformat(timespec="seconds")
        data["traceId"] = now.strftime("%Y%m%d%H%M%S") + secrets.token_hex(3)
        self.metadata_text.setPlainText(json.dumps(data, ensure_ascii=False, indent=2))
        self.log(f"已刷新 uploadTime={data['uploadTime']} traceId={data['traceId']}")

    def _format_json(self) -> None:
        try:
            data = self._read_metadata()
        except Exception as exc:  # noqa: BLE001
            self._show_error("JSON 解析失败", str(exc))
            return
        self.metadata_text.setPlainText(json.dumps(data, ensure_ascii=False, indent=2))

    def _show_error(self, title: str, message: str) -> None:
        self.result_info_label.setText(f"{title}：{message}")
        self.toast(f"{title}：{message}", "error")

    def _read_metadata(self) -> dict:
        raw = self.metadata_text.toPlainText()
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("顶层 JSON 必须是对象 { ... }")
        return data

    def _drop_order(self) -> list[str]:
        raw = self.drop_order_edit.text()
        return [item.strip() for item in raw.replace("，", ",").split(",") if item.strip()]

    def _capacity_value(self) -> int:
        value = parse_int(self.capacity_bytes_edit.text(), "容量（字节）")
        if value <= 0:
            raise ValueError("容量必须大于 0")
        return value

    def _compact_only(self) -> None:
        try:
            data = self._read_metadata()
            raw = watermark._compact_json_data(data)  # noqa: SLF001
            if raw is None:
                raise ValueError("无法规范化该 JSON")
            text = raw.decode("utf-8")
            self.result_info_label.setText(f"紧凑 JSON：{len(raw)} 字节，未裁剪")
            self.result_text.setPlainText(text)
        except Exception as exc:  # noqa: BLE001
            self._show_error("处理失败", str(exc))

    def _fit_metadata(self) -> None:
        try:
            data = self._read_metadata()
            capacity = self._capacity_value()
            _drop = self._drop_order() or list(watermark.DEFAULT_FIELD_DROP_ORDER)
            full = watermark.compact_payload_data_fitting_capacity(data, capacity)
            if full is None:
                raise RuntimeError(f"在 {capacity} 字节容量下无法容纳该元数据的任何必要字段")
            payload, truncated = full
            text = payload.decode("utf-8")
            self.result_info_label.setText(
                f"裁剪完成：{len(payload)} 字节 <= 容量 {capacity} 字节，"
                f"是否截断：{'是' if truncated else '否'}（始终输出紧凑 JSON，按字段重要性逐项裁剪）")
            self.result_text.setPlainText(text)
            self.log(f"JSON 裁剪完成：{len(payload)} 字节，truncated={truncated}")
        except Exception as exc:  # noqa: BLE001
            self.result_info_label.setText(f"处理失败：{exc}")
            self.toast(f"处理失败：{exc}", "error")

    def _copy_result(self) -> None:
        text = self.result_text.toPlainText()
        if text:
            copy_to_clipboard(self, text)
            self.log("已复制结果到剪贴板")
            self.toast("已复制处理结果", "success")
        else:
            self.toast("暂无结果可复制", "warning")

    def _save_result(self) -> None:
        text = self.result_text.toPlainText()
        if not text:
            self.toast("尚无结果可保存", "warning")
            return
        initial = self.config.get("default_output_dir", "") or str(Path.home())
        path, _ = QFileDialog.getSaveFileName(self, "保存处理结果", str(Path(initial) / "watermark_payload.json"),
                                              "JSON/文本 (*.json *.txt);;所有文件 (*)")
        if not path:
            return
        try:
            Path(path).write_text(text, encoding="utf-8")
            self.log(f"结果已保存：{path}")
            self.toast("结果已保存", "success")
        except Exception as exc:  # noqa: BLE001
            self._show_error("保存失败", str(exc))

    def focus_primary_path(self) -> bool:
        self.width_edit.setFocus()
        self.width_edit.selectAll()
        return True

    def primary_action(self) -> None:
        self._query_capacity()
