"""QcoreScanKit 水印 GUI 示例插件。

演示如何注册自定义工具、页签与事件钩子。可直接修改后点击“重新加载插件”。
"""

import tkinter as tk
from tkinter import ttk

PLUGIN_VERSION = "1.0"


def register(api):
    def inspect_current(plugin_api):
        path = plugin_api.current_image_path
        if not path:
            return {"text": "当前没有打开的图片，请先在任意页面选择一张图片。"}
        from PIL import Image
        img = Image.open(path)
        return {
            "text": f"当前图片：{path}\n尺寸：{img.width} × {img.height}\n模式：{img.mode}",
            "image": img,
        }

    api.register_tool(
        "查看当前图片信息",
        inspect_current,
        description="读取主界面最近一次选择的图片并显示尺寸与模式",
        group="示例",
    )

    # 注意：钩子回调在主线程运行，可直接使用 api.log / api.refresh
    api.register_hook("image_loaded", lambda path, _api=api: _api.log(f"打开图片：{path}"))

    def build_tab(parent, plugin_api):
        frame = ttk.Frame(parent, padding=16)
        ttk.Label(frame, text="示例插件页签", style="Title.TLabel").pack(anchor="w")
        ttk.Label(
            frame,
            text="这是由插件动态注册的页签，可自由放置任意 ttk / tk 控件并调用 watermark、blind、attack、recovery。",
            style="Subtitle.TLabel",
            wraplength=720,
        ).pack(anchor="w", pady=(6, 12))
        info = tk.StringVar(value="点击下方按钮调用核心 API")
        ttk.Label(frame, textvariable=info, style="Section.TLabel").pack(anchor="w", pady=(4, 8))

        def show_capacity():
            max_ext = plugin_api.watermark.extended_max_payload_bytes(1200, 1200)
            rec = plugin_api.watermark.recommended_payload_capacity(1200, 1200)
            info.set(f"1200x1200：扩展最大 {max_ext} 字节，推荐容量 {rec} 字节")
            plugin_api.log(info.get())

        ttk.Button(frame, text="计算 1200x1200 容量", command=show_capacity).pack(anchor="w")
        return frame

    api.register_tab("示例插件", build_tab, description="插件自定义页签示例")
