"""扫码识别：QR、一维码、Data Matrix、PDF417、Aztec 与 MaxiCode 的图片解码页，支持屏幕截图框选与剪贴板截图识别。"""

from __future__ import annotations

import json
import time
from dataclasses import asdict
from pathlib import Path
from typing import Any, Optional

from PIL import Image
from PySide6.QtCore import Qt
from PySide6.QtGui import QCursor, QGuiApplication
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QWidget,
)

from ..decoder import DecodeOptions, decode
from .common import (
    BaseTab, Card, ImagePreview, PathPicker, ResultPanel, first_image_path,
    make_button, make_label, make_scroll_body, set_active,
)
from .screenshot import (
    ScreenshotOverlay,
    macos_screen_capture_allowed,
    open_screen_recording_settings,
    save_screenshot_image,
)

EFFORT_LABELS = (
    ("Fast（快速）", "fast"),
    ("Balanced（默认）", "balanced"),
    ("Deep（强恢复）", "deep"),
)

RANGE_LABELS = (
    ("全部码制", None),
    ("仅二维码（QR）", "qr"),
    ("仅一维码（EAN/UPC/Code128/Code39/ITF/Codabar）", "1d"),
    ("仅二维矩阵（Data Matrix / PDF417 / Aztec）", "2d"),
    ("仅 MaxiCode", "maxicode"),
)

TIP_TEXT = (
    "提示\n"
    "• 支持 QR、EAN-13/UPC-A、Code 128/Code 39、ITF、Codabar、Data Matrix、PDF417、Aztec 与 MaxiCode。\n"
    "• 普通图片建议使用 Balanced；模糊、褶皱、曲面、反光或远距离小码可切换到 Deep 档。\n"
    "• 多码识别会尽量返回画面内全部结果；关闭后仅返回最可靠的一条。\n"
    "• 点击“截图识别”可直接框选屏幕区域并自动识别；也可以先截图，再点“粘贴截图”识别剪贴板图片。\n"
    "• 快捷键：Cmd/Ctrl+Enter 开始识别，Cmd/Ctrl+L 聚焦图片路径。"
)

_SYMBOLOGY_LABELS = {
    "qrcode": "QR Code",
    "qr": "QR Code",
    "ean-13": "EAN-13",
    "ean13": "EAN-13",
    "upc-a": "UPC-A",
    "upca": "UPC-A",
    "code128": "Code 128",
    "code39": "Code 39",
    "itf14": "ITF-14",
    "itf-14": "ITF-14",
    "itf": "ITF",
    "codabar": "Codabar",
    "datamatrix": "Data Matrix",
    "aztec": "Aztec",
    "pdf417": "PDF417",
    "maxicode": "MaxiCode",
}


def _symbology_label(raw: str) -> str:
    return _SYMBOLOGY_LABELS.get(str(raw).strip().lower(), str(raw))


class DecodeTab(BaseTab):
    title = "扫码识别"

    def __init__(self, parent: Optional[QWidget], app: Any) -> None:
        super().__init__(parent, app)
        self._results: list[Any] = []
        self._last_payload: dict[str, Any] = {}
        self._building = True
        self._build_ui()
        self._load_config()
        self._building = False
        self._apply_default_hint()

    # ------------------------------------------------------------------ 界面
    def _build_ui(self) -> None:
        body = make_scroll_body(self)
        self.top_grid = QGridLayout()
        self.top_grid.setHorizontalSpacing(12)
        self.top_grid.setVerticalSpacing(10)
        self._top_narrow: Optional[bool] = None

        left_card = Card("待识别图片与识别选项")
        self.image_picker = PathPicker(left_card, "图片路径", mode="open",
                                       on_change=self._on_path_changed,
                                       placeholder="选择图片，或直接拖拽图片到窗口")
        left_card.body.addWidget(self.image_picker)

        row1 = QHBoxLayout()
        self.choose_btn = make_button("选择并预览", "secondary", self._choose_image)
        self.screenshot_btn = make_button("截图识别", "secondary", self._capture_screenshot)
        self.screenshot_btn.setToolTip("框选屏幕区域，自动截取并识别其中的条码")
        self.paste_btn = make_button("粘贴截图", "secondary", self._paste_screenshot)
        self.paste_btn.setToolTip("识别剪贴板中的截图图片（先系统截图再复制，例如 Cmd/Ctrl+C）")
        self.run_btn = make_button("开始识别", "primary", self._run_decode)
        row1.addWidget(self.choose_btn)
        row1.addWidget(self.screenshot_btn)
        row1.addWidget(self.paste_btn)
        row1.addWidget(self.run_btn)
        row1.addStretch(1)
        left_card.body.addLayout(row1)

        opt_grid = QGridLayout()
        opt_grid.setHorizontalSpacing(10)
        opt_grid.setVerticalSpacing(8)
        opt_grid.addWidget(make_label("识别强度", "muted"), 0, 0)
        self.effort_combo = QComboBox()
        for label, _value in EFFORT_LABELS:
            self.effort_combo.addItem(label)
        self.effort_combo.currentIndexChanged.connect(self._save_config)
        opt_grid.addWidget(self.effort_combo, 0, 1)
        opt_grid.addWidget(make_label("识别范围", "muted"), 1, 0)
        self.range_combo = QComboBox()
        for label, _value in RANGE_LABELS:
            self.range_combo.addItem(label)
        self.range_combo.currentIndexChanged.connect(self._save_config)
        opt_grid.addWidget(self.range_combo, 1, 1)
        opt_grid.setColumnStretch(1, 1)
        left_card.body.addLayout(opt_grid)

        self.multi_cb = QCheckBox("多码识别（返回图片中的全部条码）")
        self.multi_cb.setChecked(True)
        self.multi_cb.toggled.connect(self._save_config)
        left_card.body.addWidget(self.multi_cb)

        tip = make_label(TIP_TEXT, "muted")
        tip.setWordWrap(True)
        left_card.body.addWidget(tip)
        left_card.body.addStretch(1)

        right_card = Card("图片预览")
        self.preview = ImagePreview(right_card, min_height=260)
        self.preview.setMinimumWidth(300)
        right_card.body.addWidget(self.preview)
        preview_tip = make_label("点击预览图可打开大图查看器，支持键盘左右切换；清空左侧图片路径可清除预览。", "hint")
        preview_tip.setWordWrap(True)
        right_card.body.addWidget(preview_tip)

        self.left_card = left_card
        self.right_card = right_card
        body.addLayout(self.top_grid)
        self._apply_responsive_top(self.width())

        self.result_panel = ResultPanel(self, height=190, show_copy=False,
                                        placeholder="识别结果将显示在这里（码制、内容与纠错信息）")
        self.result_text = self.result_panel.text_edit
        body.addWidget(self.result_panel)

        action_row = QHBoxLayout()
        action_row.setSpacing(8)
        self.copy_text_btn = make_button("复制识别文本", "secondary", self._copy_text)
        self.copy_json_btn = make_button("复制结果 JSON", "secondary", self._copy_json)
        self.save_json_btn = make_button("保存结果 JSON…", "secondary", self._save_json)
        self.clear_btn = make_button("清空结果", "secondary", self._clear_result)
        for btn in (self.copy_text_btn, self.copy_json_btn, self.save_json_btn, self.clear_btn):
            action_row.addWidget(btn)
        action_row.addStretch(1)
        body.addLayout(action_row)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        if hasattr(self, "top_grid"):
            self._apply_responsive_top(event.size().width())

    def _apply_responsive_top(self, width: int) -> None:
        narrow = width < 1000
        if self._top_narrow == narrow:
            return
        self._top_narrow = narrow
        grid = self.top_grid
        grid.removeWidget(self.left_card)
        grid.removeWidget(self.right_card)
        if narrow:
            grid.addWidget(self.left_card, 0, 0)
            grid.addWidget(self.right_card, 1, 0)
            grid.setColumnStretch(0, 1)
            grid.setColumnStretch(1, 0)
        else:
            grid.addWidget(self.left_card, 0, 0, Qt.AlignmentFlag.AlignTop)
            grid.addWidget(self.right_card, 0, 1)
            grid.setColumnStretch(0, 3)
            grid.setColumnStretch(1, 2)

    def _apply_default_hint(self) -> None:
        self.result_panel.set_hint("选择图片后点击“开始识别”（快捷键 Cmd/Ctrl + Enter），结果将显示在这里。")

    # ------------------------------------------------------------------ 配置
    def _load_config(self) -> None:
        section = self.config.section("decode") or {}
        try:
            effort = int(section.get("effort", 1))
            if 0 <= effort < len(EFFORT_LABELS):
                self.effort_combo.setCurrentIndex(effort)
            rng = int(section.get("range", 0))
            if 0 <= rng < len(RANGE_LABELS):
                self.range_combo.setCurrentIndex(rng)
            self.multi_cb.setChecked(bool(section.get("multi", True)))
        except Exception:  # noqa: BLE001
            pass

    def on_settings_reset(self) -> None:
        self._load_config()

    def _save_config(self, *_args) -> None:
        if getattr(self, "_building", False):
            return
        try:
            self.config.set("decode", {
                "effort": int(self.effort_combo.currentIndex()),
                "range": int(self.range_combo.currentIndex()),
                "multi": bool(self.multi_cb.isChecked()),
            })
        except Exception:  # noqa: BLE001
            pass

    # ------------------------------------------------------------------ 图片
    def on_drop_paths(self, paths: list[str]) -> bool:
        image = first_image_path(paths)
        if not image:
            self.toast("扫码识别页仅支持拖入图片文件；目录请拖到“批量处理”页", "warning")
            return False
        self.image_picker.set(image)
        self._load_preview(image)
        self.toast(f"已载入待识别图片：{Path(image).name}", "success")
        self.log(f"拖入待识别图片：{image}")
        return True

    def on_current_image_changed(self, path: str) -> None:
        try:
            if Path(path).exists() and self.image_picker.get() != path:
                self.image_picker.set(path)
                self._load_preview(path)
        except Exception:  # noqa: BLE001
            pass

    def _open_screen_recording_settings(self) -> None:
        if open_screen_recording_settings():
            self.log("已打开系统设置：隐私与安全性 → 屏幕录制")
            self.toast("请在“屏幕录制”列表中允许 Qcore 工具集，授权后重启应用", "info")
        else:
            self.toast("无法自动打开系统设置，请手动前往 系统设置 → 隐私与安全性 → 屏幕录制", "warning")

    def _capture_screenshot(self) -> None:
        """框选屏幕区域截图并在松开鼠标后自动识别。"""
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        if not macos_screen_capture_allowed(request=True):
            self.toast(
                "需要屏幕录制权限：请在 系统设置 → 隐私与安全性 → 屏幕录制 中允许 Qcore 工具集并重启应用；也可先用系统截图后点“粘贴截图”",
                "warning",
                action_text="打开系统设置",
                action=self._open_screen_recording_settings,
            )
            self.log("截图识别未执行：缺少 macOS 屏幕录制权限（点击提示可打开系统设置）")
            return
        screen = QGuiApplication.screenAt(QCursor.pos()) or QGuiApplication.primaryScreen()
        if screen is None:
            self.toast("未检测到可用屏幕，无法截图", "error")
            return
        if getattr(self, "_screenshot_selector", None) is not None:
            try:
                self._screenshot_selector.close()
            except Exception:  # noqa: BLE001
                pass
        background = screen.grabWindow(0)
        if background.isNull():
            self.toast(
                "无法获取屏幕截图：请检查 系统设置 → 隐私与安全性 → 屏幕录制 权限",
                "warning",
                action_text="打开系统设置",
                action=self._open_screen_recording_settings,
            )
            self.log("截图识别失败：无法获取屏幕画面")
            return
        selector = ScreenshotOverlay(background, screen.geometry(), screen, self)
        self._screenshot_selector = selector
        selector.captured.connect(self._on_screenshot_captured)
        selector.failed.connect(self._on_screenshot_failed)
        selector.destroyed.connect(lambda *_args: setattr(self, "_screenshot_selector", None))
        selector.open_overlay()

    def _on_screenshot_captured(self, path: str) -> None:
        self.log(f"截图识别：已截取区域并保存临时图片 {path}")
        self._set_decode_image(path, source="截图")

    def _on_screenshot_failed(self, message: str) -> None:
        self.toast(message, "error")
        self.log(f"截图识别失败：{message}")

    def _paste_screenshot(self) -> None:
        """读取剪贴板中的截图图片，保存临时 PNG 后自动识别。"""
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        clipboard = QGuiApplication.clipboard()
        if clipboard is None:
            self.toast("无法访问剪贴板", "error")
            return
        image = clipboard.image()
        if image.isNull():
            pixmap = clipboard.pixmap()
            if not pixmap.isNull():
                image = pixmap.toImage()
        if image.isNull():
            self.toast("剪贴板中没有截图图片，请先截图并复制图片", "warning")
            return
        try:
            path = save_screenshot_image(image, "clipboard")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"保存剪贴板截图失败：{exc}", "error")
            self.log(f"粘贴截图识别失败：{exc}")
            return
        self.log(f"粘贴截图识别：已从剪贴板载入截图 {path}")
        self._set_decode_image(str(path), source="剪贴板截图")

    def _set_decode_image(self, path: str, source: str = "图片") -> None:
        self.image_picker.clear_error()
        self.image_picker.set(path)
        self._load_preview(path)
        self.toast(f"已载入{source}：{Path(path).name}", "success")
        self._run_decode()

    def _choose_image(self) -> None:
        initial = ""
        if hasattr(self.config, "recent_dir"):
            initial = self.config.recent_dir("image") or ""
        path, _ = QFileDialog.getOpenFileName(
            self, "选择待识别图片", initial or str(Path.home()),
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif *.heic);;所有文件 (*)")
        if path:
            self.image_picker.set(path)
            self._load_preview(path)
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "image")

    def _clear_preview_keep_chip(self, message: str) -> None:
        old = self.preview.current_source()
        self.preview.clear(message)
        if old and hasattr(self.app, "clear_current_image"):
            try:
                self.app.clear_current_image(str(old))
            except Exception:  # noqa: BLE001
                pass

    def _on_path_changed(self, path: str) -> None:
        if not path:
            self.image_picker.clear_error()
            self._clear_preview_keep_chip("请选择待识别图片")
            self._reset_result_state()
            return
        candidate = Path(path).expanduser()
        if not candidate.exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self._clear_preview_keep_chip("图片不存在或路径无效")
            self._reset_result_state()
            return
        if not candidate.is_file():
            self.image_picker.set_error("路径不是文件")
            self._clear_preview_keep_chip("路径不是文件")
            self._reset_result_state()
            return
        self.image_picker.clear_error()
        self._load_preview(path)

    def _load_preview(self, path: str) -> None:
        if not path or not Path(path).exists():
            return
        try:
            self.preview.set_image(path)
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片无法打开：{exc}")

    def focus_primary_path(self) -> bool:
        self.image_picker.focus_entry()
        return True

    # ------------------------------------------------------------------ 识别
    def primary_action(self) -> None:
        self._run_decode()

    def _run_decode(self) -> None:
        if self.app.busy:
            self.toast("已有后台任务正在运行，请等待完成或取消", "warning")
            return
        path = self.image_picker.get()
        if not path:
            self.image_picker.set_error("请先选择一张图片")
            self.toast("请先选择一张图片", "warning")
            return
        if not Path(path).exists():
            self.image_picker.set_error("图片不存在，请检查路径")
            self.toast("图片不存在", "error")
            return
        try:
            with Image.open(path) as img:
                img.verify()
        except Exception as exc:  # noqa: BLE001
            self.image_picker.set_error(f"图片无法打开：{exc}")
            self.toast("图片无法打开", "error")
            return
        self.image_picker.clear_error()
        self._save_config()

        effort_idx = max(0, min(self.effort_combo.currentIndex(), len(EFFORT_LABELS) - 1))
        range_idx = max(0, min(self.range_combo.currentIndex(), len(RANGE_LABELS) - 1))
        effort = EFFORT_LABELS[effort_idx][1]
        symbologies = RANGE_LABELS[range_idx][1]
        multi = bool(self.multi_cb.isChecked())
        set_active(self.run_btn, False)

        def worker():
            started = time.perf_counter()
            options = DecodeOptions(effort=effort, multi=multi, allow_inverted=True,
                                    try_mirrored=True)
            results = decode(path, options, symbologies=symbologies)
            elapsed_ms = (time.perf_counter() - started) * 1000.0
            return {"results": results, "elapsed_ms": elapsed_ms,
                    "effort": effort, "range": range_idx, "multi": multi}

        self.result_panel.set_status("busy", "正在识别条码…")
        self.result_panel.set_hint("正在执行检测与解码，复杂图片在 Deep 档下可能需要数秒。")
        started = self.run_task("扫码识别", worker, on_success=self._on_success,
                                on_error=self._on_error, cancelable=False)
        if not started:
            set_active(self.run_btn, True)

    def _on_success(self, payload: Any) -> None:
        set_active(self.run_btn, True)
        self._results = list(payload.get("results") or [])
        elapsed_ms = float(payload.get("elapsed_ms") or 0.0)
        effort = str(payload.get("effort") or "balanced")
        effort_label = dict((value, label) for label, value in EFFORT_LABELS).get(effort, effort)
        self._last_payload = {
            "image": self.image_picker.get(),
            "effort": effort,
            "elapsed_ms": round(elapsed_ms, 2),
            "results": [self._result_to_dict(item) for item in self._results],
        }
        self.result_text.clear()
        if not self._results:
            self.result_panel.set_status("warning", "未识别到条码")
            self.result_panel.set_details([
                ("耗时", f"{elapsed_ms:.1f} ms"),
                ("识别强度", effort_label),
                ("结果数量", "0"),
            ])
            self.result_panel.set_hint("未检测到可解码的条码：可尝试切换 Deep 档、关闭多码限制码制或换用更清晰的图片。")
            self.toast("未识别到条码", "warning")
            self.log(f"扫码识别完成：未识别到条码（{elapsed_ms:.1f} ms）")
            return
        lines: list[str] = []
        for idx, item in enumerate(self._results, 1):
            meta: list[str] = []
            if getattr(item, "version", 0):
                meta.append(f"v{item.version}")
            if getattr(item, "ec_level", ""):
                meta.append(str(item.ec_level))
            if getattr(item, "mask", -1) >= 0:
                meta.append(f"mask {item.mask}")
            if getattr(item, "addon_text", ""):
                meta.append(f"附加码 {item.addon_text}")
            if getattr(item, "corrections", 0):
                meta.append(f"纠错 {item.corrections}")
            suffix = f"（{' / '.join(meta)}）" if meta else ""
            lines.append(f"[{idx}] {_symbology_label(item.symbology)}{suffix}\n{item.text}")
        self.result_text.setPlainText("\n\n".join(lines))
        total = len(self._results)
        counts: dict[str, int] = {}
        for item in self._results:
            key = _symbology_label(item.symbology)
            counts[key] = counts.get(key, 0) + 1
        kinds = "、".join(f"{name}×{count}" for name, count in counts.items())
        self.result_panel.set_status("success", f"识别成功 · 共 {total} 条")
        self.result_panel.set_details([
            ("耗时", f"{elapsed_ms:.1f} ms"),
            ("识别强度", effort_label),
            ("码制统计", kinds),
        ])
        self.result_panel.set_hint("点击下方按钮可复制识别文本或导出完整 JSON 结果。")
        self.toast(f"识别成功：{total} 条结果", "success")
        self.log(f"扫码识别成功：{total} 条，耗时 {elapsed_ms:.1f} ms")

    def _on_error(self, exc: Exception, _traceback: str = "") -> None:
        set_active(self.run_btn, True)
        self.result_panel.set_status("error", "识别失败")
        self.result_panel.set_hint(str(exc))
        self.toast(f"识别失败：{exc}", "error")
        self.log(f"扫码识别失败：{exc}")

    @staticmethod
    def _result_to_dict(item: Any) -> dict[str, Any]:
        data = asdict(item)
        raw = data.get("raw_bytes") or b""
        data["raw_bytes_hex"] = bytes(raw).hex()
        data.pop("raw_bytes", None)
        data["points"] = [[float(x), float(y)] for x, y in (getattr(item, "points", ()) or ())]
        return data

    # ------------------------------------------------------------------ 结果操作
    def _copy_text(self) -> None:
        text = "\n".join(item.text for item in self._results)
        if not text:
            self.toast("尚无识别文本可复制", "warning")
            return
        from .common import copy_to_clipboard
        copy_to_clipboard(self, text)
        self.toast("已复制识别文本", "success")

    def _copy_json(self) -> None:
        if not self._last_payload:
            self.toast("尚无识别结果可复制", "warning")
            return
        from .common import copy_to_clipboard
        copy_to_clipboard(self, json.dumps(self._last_payload, ensure_ascii=False, indent=2))
        self.toast("已复制结果 JSON", "success")

    def _save_json(self) -> None:
        if not self._last_payload:
            self.toast("尚无识别结果", "warning")
            return
        initial_dir = ""
        if hasattr(self.config, "recent_dir"):
            initial_dir = self.config.recent_dir("save") or ""
        env_dir = str(self.config.get("default_output_dir", "") or "")
        path, _ = QFileDialog.getSaveFileName(
            self, "保存识别结果 JSON", initial_dir or env_dir or str(Path.home()),
            "JSON (*.json);;所有文件 (*)")
        if not path:
            return
        try:
            Path(path).write_text(json.dumps(self._last_payload, ensure_ascii=False, indent=2),
                                  encoding="utf-8")
            if hasattr(self.config, "push_recent_dir"):
                self.config.push_recent_dir(Path(path).parent, "save")
            self.toast("识别结果已保存", "success")
            self.log(f"识别结果已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            self.result_panel.set_hint(f"保存失败：{exc}")
            self.toast("保存识别结果失败", "error")

    def _reset_result_state(self) -> None:
        self._results = []
        self._last_payload = {}
        self.result_text.clear()
        self.result_panel.set_details([])
        self.result_panel.set_status("idle", "就绪")
        self.result_panel.set_note("")
        self._apply_default_hint()

    def _clear_result(self) -> None:
        self._reset_result_state()
        self.toast("已清空识别结果")