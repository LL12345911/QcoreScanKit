"""字幕移除页签：对图片/视频指定区域做掩码修复（硬字幕/局部文字移除）。"""

from __future__ import annotations

import shlex
import time
from pathlib import Path
from typing import Any, Optional

from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QDoubleSpinBox, QGridLayout, QHBoxLayout, QLineEdit,
    QSpinBox, QWidget,
)

from ..subtitle_removal import (
    RegionMask,
    SubtitleRemovalOptions,
    remove_subtitle_image,
    remove_subtitle_video,
)
from .common import (
    BaseTab, Card, PathPicker, ResultPanel, make_button, make_label, make_scroll_body,
    make_text_edit,
)

IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff"}
VIDEO_SUFFIXES = {".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".flv"}


class SubtitleTab(BaseTab):
    title = "字幕移除"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._build_ui()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        body.setSpacing(12)

        in_card = Card("输入与输出")
        self.input_picker = PathPicker(
            in_card, "视频或图片", "open",
            filetypes=[("视频/图片文件",
                        "*.mp4 *.mov *.mkv *.avi *.webm *.m4v *.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff"),
                       ("所有文件", "*")],
            placeholder="选择需要移除硬字幕/局部遮挡文字的图片或视频",
            accept_drops=True, drop_kind="file",
        )
        in_card.body.addWidget(self.input_picker)
        self.output_picker = PathPicker(
            in_card, "保存为", "save",
            filetypes=[("PNG 图片", "*.png"), ("MP4 视频", "*.mp4"),
                       ("JPEG 图片", "*.jpg *.jpeg"), ("所有文件", "*")],
            placeholder="选择输出文件路径（不可与输入相同）",
        )
        in_card.body.addWidget(self.output_picker)
        tip = make_label(
            "说明\n"
            "• 可直接把视频/图片文件拖入本页或输入框；只对指定区域/检测到的文字区域做修复，掩码外像素保持不变。\n"
            "• 视频采用 ffmpeg 流式管道处理，中间帧不落盘，默认保留原音轨与分辨率帧率。\n"
            "• 默认 classical 后端为纯 NumPy 修复；opencv 后端需本机已安装 opencv-python；"
            "external 后端通过外部命令传入 frame.png、mask.png、output.png。",
            "hint",
        )
        tip.setWordWrap(True)
        in_card.body.addWidget(tip)
        body.addWidget(in_card)

        cfg_card = Card("修复区域与参数")
        cfg_card.body.addWidget(make_label("修复区域（每行一个 X,Y,W,H；启用外部检测时可留空）", "muted"))
        self.regions_edit = make_text_edit(
            "例如：80,860,1120,100\n每行一个矩形区域，坐标与宽高为像素整数", readonly=False)
        self.regions_edit.setMinimumHeight(76)
        cfg_card.body.addWidget(self.regions_edit)

        grid = QGridLayout()
        grid.setHorizontalSpacing(10)
        grid.setVerticalSpacing(8)
        grid.addWidget(make_label("修复后端", "muted"), 0, 0)
        self.backend_combo = QComboBox()
        self.backend_combo.addItem("classical（纯 NumPy，默认）", "classical")
        self.backend_combo.addItem("opencv（需安装 opencv-python）", "opencv")
        self.backend_combo.addItem("external（外部命令）", "external")
        grid.addWidget(self.backend_combo, 0, 1)

        grid.addWidget(make_label("掩码外扩", "muted"), 0, 2)
        self.dilate_spin = QSpinBox()
        self.dilate_spin.setRange(0, 40)
        self.dilate_spin.setValue(4)
        self.dilate_spin.setSuffix(" px")
        grid.addWidget(self.dilate_spin, 0, 3)

        grid.addWidget(make_label("OpenCV 半径", "muted"), 1, 0)
        self.radius_spin = QSpinBox()
        self.radius_spin.setRange(1, 15)
        self.radius_spin.setValue(3)
        grid.addWidget(self.radius_spin, 1, 1)

        grid.addWidget(make_label("CRF（视频）", "muted"), 1, 2)
        self.crf_spin = QSpinBox()
        self.crf_spin.setRange(0, 51)
        self.crf_spin.setValue(18)
        grid.addWidget(self.crf_spin, 1, 3)

        grid.addWidget(make_label("编码预设", "muted"), 2, 0)
        self.preset_combo = QComboBox()
        for name in ("ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow"):
            self.preset_combo.addItem(name)
        self.preset_combo.setCurrentText("medium")
        grid.addWidget(self.preset_combo, 2, 1)

        self.audio_cb = QCheckBox("保留原音轨（视频）")
        self.audio_cb.setChecked(True)
        grid.addWidget(self.audio_cb, 2, 2, 1, 2)

        grid.addWidget(make_label("external 修复命令", "muted"), 3, 0)
        self.inpaint_cmd_edit = QLineEdit()
        self.inpaint_cmd_edit.setPlaceholderText("以空格分隔，例如：python /path/to/adapter.py")
        grid.addWidget(self.inpaint_cmd_edit, 3, 1, 1, 3)

        grid.addWidget(make_label("检测后端（视频）", "muted"), 4, 0)
        self.detect_combo = QComboBox()
        self.detect_combo.addItem("none（手动区域）", "none")
        self.detect_combo.addItem("external（外部检测命令）", "external")
        grid.addWidget(self.detect_combo, 4, 1)

        grid.addWidget(make_label("采样步长", "muted"), 4, 2)
        self.sample_spin = QSpinBox()
        self.sample_spin.setRange(0, 60)
        self.sample_spin.setValue(0)
        self.sample_spin.setSpecialValueText("自动")
        self.sample_spin.setToolTip("0 表示按帧率自动（2/3/4）；也可指定固定步长")
        grid.addWidget(self.sample_spin, 4, 3)

        grid.addWidget(make_label("external 检测命令", "muted"), 5, 0)
        self.detect_cmd_edit = QLineEdit()
        self.detect_cmd_edit.setPlaceholderText("以空格分隔，后接 frame.png regions.json")
        grid.addWidget(self.detect_cmd_edit, 5, 1, 1, 2)

        grid.addWidget(make_label("场景阈值", "muted"), 5, 3)
        self.scene_spin = QDoubleSpinBox()
        self.scene_spin.setRange(0.0, 1.0)
        self.scene_spin.setDecimals(2)
        self.scene_spin.setSingleStep(0.05)
        self.scene_spin.setValue(0.35)
        grid.addWidget(self.scene_spin, 5, 3)

        grid.setColumnStretch(1, 1)
        grid.setColumnStretch(3, 1)
        cfg_card.body.addLayout(grid)

        btn_row = QHBoxLayout()
        self.run_btn = make_button("开始移除字幕", "primary", self._run)
        self.clear_btn = make_button("清空", "ghost", self._clear)
        btn_row.addWidget(self.run_btn)
        btn_row.addWidget(self.clear_btn)
        btn_row.addStretch(1)
        cfg_card.body.addLayout(btn_row)
        body.addWidget(cfg_card)

        self.result_panel = ResultPanel(
            self, height=140, show_copy=True, placeholder="处理结果将显示在这里",
            copy_text="复制处理结果")
        body.addWidget(self.result_panel)
        body.addStretch(1)

    # ------------------------------------------------------------------ 辅助
    def on_drop_paths(self, paths: list[str]) -> bool:
        for item in paths:
            path = Path(item)
            if path.is_file() and path.suffix.lower() in (IMAGE_SUFFIXES | VIDEO_SUFFIXES):
                self.input_picker.set(str(path))
                self.toast(f"已载入待处理文件：{path.name}", "success")
                return True
        return False

    def focus_primary_path(self) -> bool:
        self.input_picker.focus_entry()
        return True

    def _parse_regions(self) -> tuple[RegionMask, ...]:
        raw = self.regions_edit.toPlainText().replace(";", "\n").replace("；", "\n")
        regions: list[RegionMask] = []
        for line in raw.splitlines():
            line = line.strip()
            if not line:
                continue
            parts = [p.strip() for p in line.replace("，", ",").split(",")]
            if len(parts) != 4:
                raise ValueError(f"区域格式应为 X,Y,W,H：{line}")
            try:
                values = [int(p) for p in parts]
            except ValueError as exc:
                raise ValueError(f"区域坐标必须是整数：{line}") from exc
            regions.append(RegionMask(*values))
        return tuple(regions)

    def _parse_command(self, text: str, label: str) -> tuple[str, ...]:
        text = text.strip()
        if not text:
            return ()
        try:
            return tuple(shlex.split(text))
        except ValueError as exc:
            raise ValueError(f"{label}格式无效：{exc}") from exc

    def _show_error(self, message: str) -> None:
        self.result_panel.set_status("error", "操作失败")
        self.result_panel.set_result("")
        self.result_panel.set_hint(message)
        self.toast(message, "error")

    # ------------------------------------------------------------------ 操作
    def _run(self) -> None:
        source = self.input_picker.get()
        target = self.output_picker.get()
        if not source:
            self._show_error("请先选择输入图片或视频")
            return
        if not target:
            self._show_error("请选择输出文件路径")
            return
        src_path = Path(source)
        if not src_path.exists():
            self._show_error(f"输入文件不存在：{source}")
            return
        if src_path.resolve() == Path(target).resolve():
            self._show_error("输出路径不能与输入路径相同")
            return
        try:
            regions = self._parse_regions()
            inpaint_command = self._parse_command(self.inpaint_cmd_edit.text(), "external 修复命令")
            detect_command = self._parse_command(self.detect_cmd_edit.text(), "external 检测命令")
            sample_step: int | str = "auto" if self.sample_spin.value() == 0 else int(self.sample_spin.value())
            opts = SubtitleRemovalOptions(
                enabled=True,
                regions=regions,
                mask_dilate=int(self.dilate_spin.value()),
                inpaint_backend=self.backend_combo.currentData(),
                inpaint_command=inpaint_command,
                inpaint_radius=int(self.radius_spin.value()),
                detect_backend=self.detect_combo.currentData(),
                detect_command=detect_command,
                sample_step=sample_step,
                scene_cut_threshold=float(self.scene_spin.value()),
                crf=int(self.crf_spin.value()),
                preset=self.preset_combo.currentText(),
                preserve_audio=bool(self.audio_cb.isChecked()),
            )
        except (ValueError, TypeError) as exc:
            self._show_error(f"参数错误：{exc}")
            return
        is_image = src_path.suffix.lower() in IMAGE_SUFFIXES
        cancel_event = self.app.cancel_event

        def worker():
            started = time.perf_counter()

            def on_progress(done: int, total: int) -> None:
                fraction = (done / float(total)) if total and total > 0 else 0.0
                text = f"处理帧 {done}/{total}" if total and total > 0 else f"处理帧 {done}"
                self.app.post_progress(fraction, text)

            if is_image:
                result = remove_subtitle_image(source, target, opts)
            else:
                result = remove_subtitle_video(
                    source, target, opts,
                    progress=on_progress, cancel_check=cancel_event.is_set)
            return result, time.perf_counter() - started

        self.result_panel.set_status("busy", "正在移除字幕…")
        self.result_panel.set_result("")
        self.result_panel.set_hint("任务在后台执行，可点击底部“取消”停止；结果将输出到新文件，不修改源文件。")
        self.run_btn.setEnabled(False)
        ok = self.run_task("字幕移除", worker, on_success=self._on_done,
                           on_error=self._on_error, cancelable=True)
        if not ok:
            self.run_btn.setEnabled(True)

    def _on_done(self, data: Any) -> None:
        self.run_btn.setEnabled(True)
        result, elapsed = data
        self.result_panel.set_status("success", "处理完成")
        self.result_panel.set_result(result.output_path)
        details = [
            ("处理帧数", str(result.frames_processed)),
            ("使用区域数", str(len(result.regions_used))),
            ("耗时", f"{elapsed:.2f} s"),
        ]
        if result.detection_calls:
            details.append(("检测调用次数", str(result.detection_calls)))
        self.result_panel.set_details(details)
        self.result_panel.set_hint("输出文件已生成，源文件未被修改。")
        self.toast(f"字幕移除完成：{result.output_path}", "success")
        self.log(f"字幕移除完成：{result.output_path}（处理 {result.frames_processed} 帧，耗时 {elapsed:.2f}s）")

    def _on_error(self, exc: Exception, tb: str) -> None:
        self.run_btn.setEnabled(True)
        message = getattr(exc, "message", str(exc))
        self.result_panel.set_status("error", "处理失败")
        self.result_panel.set_result("")
        self.result_panel.set_details([])
        self.result_panel.set_hint(message)
        self.toast(f"字幕移除失败：{message}", "error")
        self.log(f"字幕移除失败：{message}\n{tb}")

    def _clear(self) -> None:
        self.input_picker.set("")
        self.output_picker.set("")
        self.regions_edit.clear()
        self.result_panel.set_status("idle", "就绪")
        self.result_panel.set_result("")
        self.result_panel.set_details([])
        self.result_panel.set_hint("")
