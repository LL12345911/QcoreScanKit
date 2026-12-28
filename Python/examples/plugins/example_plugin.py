"""QcoreScanKit 水印 GUI 示例插件。

演示如何注册自定义工具、页签与事件钩子。可直接修改后点击“重新加载插件”。
"""

from PySide6.QtWidgets import QLabel, QPushButton, QVBoxLayout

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
        layout = QVBoxLayout(parent)
        layout.setContentsMargins(20, 16, 20, 16)
        layout.setSpacing(10)
        title = QLabel("示例插件页签")
        title.setObjectName("title")
        layout.addWidget(title)
        desc = QLabel("这是由插件动态注册的页签，可自由放置任意 PySide6 控件并调用 watermark、blind、attack、recovery。")
        desc.setObjectName("hint")
        desc.setWordWrap(True)
        layout.addWidget(desc)
        info = QLabel("点击下方按钮调用核心 API")
        info.setObjectName("section")
        info.setWordWrap(True)
        layout.addWidget(info)

        def show_capacity():
            max_ext = plugin_api.watermark.extended_max_payload_bytes(1200, 1200)
            rec = plugin_api.watermark.recommended_payload_capacity(1200, 1200)
            info.setText(f"1200x1200：扩展最大 {max_ext} 字节，推荐容量 {rec} 字节")
            plugin_api.log(info.text())

        btn = QPushButton("计算 1200x1200 容量")
        btn.clicked.connect(show_capacity)
        layout.addWidget(btn)
        layout.addStretch(1)
        return parent

    api.register_tab("示例插件", build_tab, description="插件自定义页签示例")
