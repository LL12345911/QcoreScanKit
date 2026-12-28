"""容量与 JSON 裁剪页签：容量查询、上传元数据构造、紧凑 JSON 与按容量自动裁剪。"""

from __future__ import annotations

import json
import secrets
from datetime import datetime
from pathlib import Path

from tkinter import filedialog, messagebox, ttk
import tkinter as tk

from PIL import Image

from .. import blind, watermark
from .common import (
    BaseTab, PathPicker, ScrollableFrame, copy_to_clipboard, make_text, parse_int,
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

    def build(self) -> None:
        scroll = ScrollableFrame(self, self.theme)
        scroll.pack(fill="both", expand=True)
        body = scroll.inner
        body.columnconfigure(0, weight=1, uniform="cap")
        body.columnconfigure(1, weight=1, uniform="cap")

        ttk.Label(body, text="容量查询与元数据 JSON 裁剪", style="Title.TLabel").grid(
            row=0, column=0, columnspan=2, sticky="w")
        ttk.Label(body, text="按图片像素尺寸实时计算可嵌入容量，并支持把上传元数据规范化为紧凑 JSON、按容量逐项裁剪。",
                  style="Subtitle.TLabel").grid(row=1, column=0, columnspan=2, sticky="w", pady=(2, 10))

        # 左：容量
        cap = ttk.Labelframe(body, text="图片容量查询", padding=10)
        cap.grid(row=2, column=0, sticky="nsew", padx=(0, 8))
        row = ttk.Frame(cap)
        row.pack(fill="x")
        ttk.Label(row, text="宽").pack(side="left")
        self.width_var = tk.StringVar(value="600")
        self.height_var = tk.StringVar(value="600")
        ttk.Entry(row, textvariable=self.width_var, width=6).pack(side="left", padx=(4, 8))
        ttk.Label(row, text="高").pack(side="left")
        ttk.Entry(row, textvariable=self.height_var, width=6).pack(side="left", padx=(4, 8))
        ttk.Button(row, text="计算", style="Accent.TButton", command=self._query_capacity).pack(side="left")
        size_tools = ttk.Frame(cap)
        size_tools.pack(fill="x", pady=(6, 0))
        ttk.Button(size_tools, text="读取图片尺寸", style="Small.TButton",
                   command=self._fill_from_image).pack(side="left")
        self.width_var.trace_add("write", lambda *_: self._schedule_query())
        self.height_var.trace_add("write", lambda *_: self._schedule_query())
        presets = ttk.Frame(cap)
        presets.pack(fill="x", pady=(8, 0))
        ttk.Label(presets, text="常用尺寸", style="Muted.TLabel").pack(anchor="w")
        preset_grid = ttk.Frame(presets)
        preset_grid.pack(fill="x", pady=(4, 0))
        for col in range(2):
            preset_grid.columnconfigure(col, weight=1, uniform="cap_preset")
        for idx, (text, w, h) in enumerate((
            ("640×480", 640, 480), ("1080×1920", 1080, 1920),
            ("1200×1200", 1200, 1200), ("2000×2000", 2000, 2000),
            ("4000×3000", 4000, 3000), ("4800万像素", 8000, 6000),
        )):
            ttk.Button(preset_grid, text=text, style="Small.TButton",
                       command=lambda a=w, b=h: self._set_size(a, b)).grid(
                row=idx // 2, column=idx % 2, sticky="ew", padx=2, pady=2)
        self.capacity_text = make_text(cap, self.theme, height=13)
        self.capacity_text.pack(fill="both", expand=True, pady=(8, 0))
        self._last_capacity_bytes = None
        self._query_job = None
        self.capacity_text.insert("1.0", "点击“计算”查看容量")

        # 文本占用检查
        usage_box = ttk.Labelframe(cap, text="载荷占用检查", padding=8)
        usage_box.pack(fill="x", pady=(8, 0))
        usage_row = ttk.Frame(usage_box)
        usage_row.pack(fill="x")
        ttk.Label(usage_row, text="待检查文本").pack(side="left")
        self.usage_var = tk.StringVar(value="")
        self.usage_entry = ttk.Entry(usage_row, textvariable=self.usage_var, width=12)
        self.usage_entry.pack(side="left", fill="x", expand=True, padx=(6, 6))
        self.usage_var.trace_add("write", lambda *_: self._update_usage())
        self.go_generate_btn = ttk.Button(usage_row, text="去生成水印", style="Accent.TButton",
                                          command=self._go_generate)
        self.go_generate_btn.pack(side="left")
        self.usage_label_var = tk.StringVar(value="")
        self._usage_holder = ttk.Frame(usage_box, height=42)
        self._usage_holder.pack(fill="x", pady=(4, 0))
        self._usage_holder.pack_propagate(False)
        self.usage_label = ttk.Label(self._usage_holder, textvariable=self.usage_label_var,
                                     style="Muted.TLabel", wraplength=390, justify="left",
                                     anchor="nw")
        self.usage_label.pack(fill="both", expand=True)

        # 右：元数据
        meta_box = ttk.Labelframe(body, text="上传元数据 JSON 与裁剪", padding=10)
        meta_box.grid(row=2, column=1, sticky="nsew", padx=(8, 0))
        tools = ttk.Frame(meta_box)
        tools.pack(fill="x")
        ttk.Button(tools, text="填入示例", command=self._fill_sample).pack(side="left")
        ttk.Button(tools, text="刷新时间 / traceId", command=self._refresh_upload_fields).pack(side="left", padx=(8, 0))
        tools2 = ttk.Frame(meta_box)
        tools2.pack(fill="x", pady=(6, 0))
        ttk.Button(tools2, text="格式化 JSON", style="Small.TButton", command=self._format_json).pack(side="left")
        self.metadata_text = make_text(meta_box, self.theme, height=12)
        self.metadata_text.pack(fill="both", expand=True, pady=(6, 6))
        self.metadata_text.insert("1.0", json.dumps(self._fresh_metadata(), ensure_ascii=False, indent=2))

        opt_row = ttk.Frame(meta_box)
        opt_row.pack(fill="x")
        self.use_capacity = tk.BooleanVar(value=True)
        ttk.Checkbutton(opt_row, text="使用左侧计算出的容量", variable=self.use_capacity,
                        command=self._sync_capacity_entry).pack(side="left")
        ttk.Label(opt_row, text="容量（字节）").pack(side="left", padx=(10, 4))
        self.capacity_bytes_var = tk.StringVar(value="120")
        self.capacity_entry = ttk.Entry(opt_row, textvariable=self.capacity_bytes_var, width=8)
        self.capacity_entry.pack(side="left")
        ttk.Label(meta_box, text="丢弃顺序（逗号分隔，按顺序逐项删除次要字段，可留空使用默认顺序）",
                  style="Muted.TLabel", wraplength=350, justify="left").pack(anchor="w", pady=(6, 2))
        self.drop_order_var = tk.StringVar(value=", ".join(watermark.DEFAULT_FIELD_DROP_ORDER))
        ttk.Entry(meta_box, textvariable=self.drop_order_var).pack(fill="x")
        act = ttk.Frame(meta_box)
        act.pack(fill="x", pady=(10, 0))
        ttk.Button(act, text="紧凑化并按容量裁剪", style="Accent.TButton", command=self._fit_metadata).pack(side="left")
        ttk.Button(act, text="仅紧凑化不裁剪", command=self._compact_only).pack(side="left", padx=(8, 0))
        act2 = ttk.Frame(meta_box)
        act2.pack(fill="x", pady=(8, 0))
        ttk.Button(act2, text="复制结果", style="Small.TButton", command=self._copy_result).pack(side="left")
        ttk.Button(act2, text="保存结果…", style="Small.TButton", command=self._save_result).pack(side="left", padx=(8, 0))

        # 下：结果
        result_box = ttk.Labelframe(body, text="处理结果", padding=10)
        result_box.grid(row=3, column=0, columnspan=2, sticky="nsew", pady=(10, 0))
        self.result_info_var = tk.StringVar(value="尚未处理")
        ttk.Label(result_box, textvariable=self.result_info_var, style="Section.TLabel").pack(anchor="w")
        self.result_text = make_text(result_box, self.theme, height=8)
        self.result_text.pack(fill="both", expand=True, pady=(6, 0))

        self._sync_capacity_entry()
        self._query_capacity()

    # ------------------------------------------------------------------ 容量
    def _schedule_query(self):
        if self._query_job is not None:
            try:
                self.after_cancel(self._query_job)
            except tk.TclError:
                pass
        try:
            self._query_job = self.after(120, self._run_scheduled_query)
        except tk.TclError:
            self._query_job = None

    def _run_scheduled_query(self):
        self._query_job = None
        self._query_capacity()

    def _set_size(self, w: int, h: int):
        self.width_var.set(str(w))
        self.height_var.set(str(h))
        self._query_capacity()

    def _fill_from_image(self):
        initial = None
        if self.config is not None:
            initial = self.config.recent_dir("image") or None
        path = filedialog.askopenfilename(parent=self, title="选择图片读取尺寸", initialdir=initial or None,
                                          filetypes=[("图片文件", "*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff"),
                                                     ("所有文件", "*.*")])
        if not path:
            return
        try:
            with Image.open(path) as img:
                self.width_var.set(str(img.width))
                self.height_var.set(str(img.height))
            self._query_capacity()
            if self.config is not None:
                self.config.push_recent_dir(Path(path).parent, "image")
            self.toast(f"已读取尺寸：{self.width_var.get()}×{self.height_var.get()}", kind="success")
        except Exception as exc:  # noqa: BLE001
            self.usage_label_var.set(f"读取失败：{exc}")
            self.toast(f"读取失败：{exc}", kind="error")

    def _query_capacity(self):
        try:
            w = parse_int(self.width_var.get(), "宽度")
            h = parse_int(self.height_var.get(), "高度")
            if w <= 0 or h <= 0:
                raise ValueError("宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self.capacity_text.delete("1.0", "end")
            self.capacity_text.insert("1.0", f"参数错误：{exc}")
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
        self.capacity_text.delete("1.0", "end")
        self.capacity_text.insert("1.0", "\n".join(lines))
        if rec > 0:
            self._last_capacity_bytes = int(rec)
            if self.use_capacity.get():
                self.capacity_bytes_var.set(str(self._last_capacity_bytes))
        self._update_usage()

    def _update_usage(self):
        if not hasattr(self, "usage_label_var"):
            return
        text = self.usage_var.get()
        size = len(text.encode("utf-8"))
        cap = self._last_capacity_bytes
        if cap is None:
            self.usage_label_var.set(f"当前文本：{size} 字节（UTF-8）")
            return
        remain = cap - size
        if size == 0:
            self.usage_label_var.set(f"当前文本：0 字节（UTF-8）；推荐容量：{cap} 字节")
        elif remain >= 0:
            self.usage_label_var.set(f"当前文本：{size} 字节（UTF-8）；推荐容量：{cap} 字节；剩余：{remain} 字节")
        else:
            self.usage_label_var.set(f"当前文本：{size} 字节（UTF-8）；超过推荐容量 {cap} 字节（超出 {-remain} 字节），请缩短文本或使用更大图片")

    def _go_generate(self):
        try:
            w = parse_int(self.width_var.get(), "宽度")
            h = parse_int(self.height_var.get(), "高度")
            if w <= 0 or h <= 0:
                raise ValueError("宽高必须大于 0")
        except Exception as exc:  # noqa: BLE001
            self.toast(f"参数错误：{exc}", kind="error")
            return
        gen = self.app.tab_widgets.get("generate")
        if gen is None:
            return
        payload = self.usage_var.get() or self.result_text.get("1.0", "end-1c").strip()
        if payload:
            gen.payload_text.delete("1.0", "end")
            gen.payload_text.insert("1.0", payload)
        gen.source_mode.set("blank")
        gen._sync_source()
        gen.width_var.set(str(w))
        gen.height_var.set(str(h))
        try:
            gen.size_preset.set(f"{w} x {h}" if f"{w} x {h}" in gen.size_preset.cget("values") else "自定义")
        except tk.TclError:
            pass
        gen.algorithm.current(0)
        gen._update_capacity()
        self.app._select_tab("generate")
        self.toast("已带入尺寸与载荷，可直接点击“生成并保存”", kind="success")
        self.log(f"已把容量参数 {w}×{h} 与载荷带入生成页")

    def _sync_capacity_entry(self):
        if self.use_capacity.get() and self._last_capacity_bytes:
            self.capacity_bytes_var.set(str(self._last_capacity_bytes))
        self.capacity_entry.configure(state="disabled" if self.use_capacity.get() else "normal")
        self._update_usage()

    # ------------------------------------------------------------------ 元数据
    def _fresh_metadata(self) -> dict:
        data = dict(SAMPLE_METADATA)
        now = datetime.now().astimezone()
        data["uploadTime"] = now.isoformat(timespec="seconds")
        data["traceId"] = now.strftime("%Y%m%d%H%M%S") + secrets.token_hex(3)
        return data

    def _fill_sample(self):
        self.metadata_text.delete("1.0", "end")
        self.metadata_text.insert("1.0", json.dumps(self._fresh_metadata(), ensure_ascii=False, indent=2))

    def _refresh_upload_fields(self):
        try:
            data = self._read_metadata()
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("JSON 解析失败", str(exc), parent=self)
            return
        now = datetime.now().astimezone()
        data["uploadTime"] = now.isoformat(timespec="seconds")
        data["traceId"] = now.strftime("%Y%m%d%H%M%S") + secrets.token_hex(3)
        self.metadata_text.delete("1.0", "end")
        self.metadata_text.insert("1.0", json.dumps(data, ensure_ascii=False, indent=2))
        self.log(f"已刷新 uploadTime={data['uploadTime']} traceId={data['traceId']}")

    def _format_json(self):
        try:
            data = self._read_metadata()
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("JSON 解析失败", str(exc), parent=self)
            return
        self.metadata_text.delete("1.0", "end")
        self.metadata_text.insert("1.0", json.dumps(data, ensure_ascii=False, indent=2))

    def _read_metadata(self) -> dict:
        raw = self.metadata_text.get("1.0", "end-1c")
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("顶层 JSON 必须是对象 { ... }")
        return data

    def _drop_order(self) -> list[str]:
        raw = self.drop_order_var.get()
        return [item.strip() for item in raw.replace("，", ",").split(",") if item.strip()]

    def _capacity_value(self) -> int:
        value = parse_int(self.capacity_bytes_var.get(), "容量（字节）")
        if value <= 0:
            raise ValueError("容量必须大于 0")
        return value

    def _compact_only(self):
        try:
            data = self._read_metadata()
            raw = watermark._compact_json_data(data)  # noqa: SLF001
            if raw is None:
                raise ValueError("无法规范化该 JSON")
            text = raw.decode("utf-8")
            self.result_info_var.set(f"紧凑 JSON：{len(raw)} 字节，未裁剪")
            self.result_text.delete("1.0", "end")
            self.result_text.insert("1.0", text)
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("处理失败", str(exc), parent=self)

    def _fit_metadata(self):
        try:
            data = self._read_metadata()
            capacity = self._capacity_value()
            drop = self._drop_order() or list(watermark.DEFAULT_FIELD_DROP_ORDER)
            full = watermark.compact_payload_data_fitting_capacity(data, capacity)
            if full is None:
                raise RuntimeError(f"在 {capacity} 字节容量下无法容纳该元数据的任何必要字段")
            payload, truncated = full
            text = payload.decode("utf-8")
            self.result_info_var.set(
                f"裁剪完成：{len(payload)} 字节 <= 容量 {capacity} 字节，"
                f"是否截断：{'是' if truncated else '否'}（优先紧凑 JSON + 丢弃顺序，必要时为 v1 核心串）")
            self.result_text.delete("1.0", "end")
            self.result_text.insert("1.0", text)
            self.log(f"JSON 裁剪完成：{len(payload)} 字节，truncated={truncated}")
        except Exception as exc:  # noqa: BLE001
            self.result_info_var.set(f"处理失败：{exc}")
            messagebox.showerror("处理失败", str(exc), parent=self)

    def _copy_result(self):
        text = self.result_text.get("1.0", "end-1c")
        if text:
            copy_to_clipboard(self, text)
            self.log("已复制结果到剪贴板")
            self.toast("已复制处理结果", kind="success")
        else:
            self.toast("暂无结果可复制", kind="warning")

    def _save_result(self):
        text = self.result_text.get("1.0", "end-1c")
        if not text:
            messagebox.showinfo("提示", "尚无结果可保存", parent=self)
            return
        path = filedialog.asksaveasfilename(parent=self, title="保存处理结果", initialfile="watermark_payload.json",
                                            defaultextension=".json", filetypes=[("JSON/文本", "*.json *.txt"), ("所有文件", "*.*")])
        if not path:
            return
        try:
            Path(path).write_text(text, encoding="utf-8")
            self.log(f"结果已保存：{path}")
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("保存失败", str(exc), parent=self)