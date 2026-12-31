"""应用版本更新记录（供「关于」页展示）。"""

from __future__ import annotations

import re
from typing import Any

VERSION_HISTORY: tuple[dict[str, Any], ...] = (
    {
        "version": "1.4.0",
        "date": "2026-12-31",
        "summary": "新增文本水印与字幕移除，水印恢复增强，导航与设置体验优化，扩展多平台打包。",
        "items": (
            "新增纯文本零宽盲水印、文本水印包导出与 CLI 子命令，桌面端新增「文本水印」页签。",
            "新增区域掩码字幕移除、时间采样检测与可插拔修复后端，桌面端新增「字幕移除」页签；打包自动集成 ffmpeg/ffprobe 与 OpenCV。",
            "盲水印恢复新增参考图自动配准、透视恢复、逐通道自适应解码实验入口及多级 DWT 实验档位与 A/B 评测脚本。",
            "扫码识别页新增截图识别与屏幕录制权限引导；清空图片时同步清理预览、结果与当前图片。",
            "导航栏支持分类折叠、拖动调宽、收起/展开、悬停预览与恢复默认；设置页支持配置导航栏条目显示/隐藏。",
            "新增自定义插件环境与检查更新界面；拆分设置页与关于页；优化 macOS 原生标题栏、当前图片控件与导航图标。",
            "打包支持 macOS x64/arm64/arm64e.x1、Windows x64/arm64、Linux glibc x64/arm64 与 Linux musl 七种架构，并生成 deb/rpm/pkg.tar.zst/apk 原生安装包。",
            "修复图片/二进制嵌入模式下生成按钮显示、大图预览刷新/保存及任务取消响应等问题。",
        ),
    },
    {
        "version": "1.3.0",
        "date": "2026-12-30",
        "summary": "正式更名为 Qcore 工具集，补齐图片/二进制水印 GUI 与跨端能力，增强水印鲁棒性与桌面体验。",
        "items": (
            "应用更名为「Qcore 工具集」，版本升级至 1.3.0。",
            "Python 与 iOS 水印页面支持图片水印与二进制数据载荷，并同步到桌面应用与 Demo。",
            "水印引擎新增共享 C 内核、下采样增强、多层叠加、几何搜索、块级置信图与局部篡改定位。",
            "支持 GIF 动图与视频水印（逐帧嵌入与帧间投票提取），批量处理加入并发 worker 与断点续跑。",
            "大图查看支持放大/缩小与拖拽查看细节；批量结果图片支持保存到本地。",
            "iOS 扫码时保持屏幕常亮；桌面端表格列宽可调整，禁用控件按状态隐藏，任务取消更及时。",
        ),
    },
    {
        "version": "1.2.0",
        "date": "2026-12-29",
        "summary": "新增二维码样式生成、完整条码解码与多平台多架构打包，系统优化桌面界面与视觉体验。",
        "items": (
            "二维码生成支持码点/码眼形状、渐变与前景图填充、Logo 圆角等样式配置，并提供预设模板与样式编辑器。",
            "Python 新增码生成页与扫码识别页，移植 QR、一维码、Data Matrix、PDF417、Aztec、MaxiCode 解码引擎及 CLI。",
            "打包支持 macOS x64/arm64、Windows x64/arm64、Linux glibc 与 Alpine musl 多架构，并自动生成 Linux 原生安装包。",
            "优化浅色/深色主题、导航栏图标、卡片布局、大图预览与缩略图记忆等界面细节。",
            "优化盲水印平滑区可见性并补充画质回归测试；支持窗口最小/最大尺寸设置及 macOS 标题栏主题同步。",
            "修复二维码花式预设、镜像开关、彩色通道回退及一维码多码附加码等问题。",
        ),
    },
    {
        "version": "1.0.0",
        "date": "2026-12-21",
        "summary": "QcoreScanKit 首个正式版本，提供 iOS 扫码识别、多码扫描与盲水印能力。",
        "items": (
            "支持 QR Code、EAN-13/UPC-A、Code 128/39、ITF、Codabar、PDF417、Data Matrix、Aztec、MaxiCode 识别。",
            "支持相机实时扫描、相册识图、多码识别与手动选择，增强模糊、褶皱、曲面、远距离与留白场景恢复。",
            "提供扫描性能优化、时间预算、噪声预筛、跨帧 ROI 跟踪与扫描页热管理。",
            "提供图片/视频盲水印生成与提取、裁剪/旋转/透视/缩放恢复能力。",
            "提供 iOS Demo、CocoaPods/SPM 集成说明与二维码样式生成能力。",
        ),
    },
)

def _clean_markdown_text(text: str) -> str:
    """把常见 Markdown 行内标记转为适合 QLabel 展示的纯文本。"""
    value = str(text or "").strip()
    value = re.sub(r"!\[([^\]]*)\]\(([^)]+)\)", r"\1", value)
    value = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", lambda m: f"{m.group(1)}（{m.group(2)}）", value)
    value = re.sub(r"`([^`]+)`", r"\1", value)
    value = value.replace("**", "").replace("__", "")
    return value.strip()


def format_release_notes(body: str) -> list[str]:
    """解析 GitHub Release 的 Markdown 正文为逐行展示文本。

    标题行以“▍”开头，一级圆点使用“• ”，嵌套圆点使用“◦ ”，其余按段落保留。
    仅做轻量文本转换，不执行或信任远程 HTML。
    """
    lines: list[str] = []
    for raw_line in str(body or "").replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        raw = raw_line.rstrip()
        stripped = raw.strip()
        if not stripped or re.fullmatch(r"[-*_]{3,}", stripped):
            continue
        heading = re.match(r"^(#{1,6})\s+(.*)$", stripped)
        if heading:
            level = len(heading.group(1))
            text = _clean_markdown_text(heading.group(2))
            if not text or level == 1:
                continue
            lines.append(f"▍{text}")
            continue
        bullet = re.match(r"^(\s*)[-*+]\s+(.*)$", raw)
        if bullet:
            indent = len(bullet.group(1).replace("\t", "  "))
            text = _clean_markdown_text(bullet.group(2))
            if not text:
                continue
            lines.append(("  ◦ " if indent >= 2 else "• ") + text)
            continue
        if stripped.startswith("发布日期："):
            continue
        text = _clean_markdown_text(stripped)
        if text:
            lines.append(text)
    return lines


__all__ = ["VERSION_HISTORY", "format_release_notes"]
