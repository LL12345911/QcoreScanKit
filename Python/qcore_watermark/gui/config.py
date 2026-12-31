"""图形界面配置持久化：主题、窗口尺寸、最近目录与各页默认参数。"""

from __future__ import annotations

import copy
import json
import os
from pathlib import Path
from typing import Any, Optional

MAX_RECENT_DIRS = 10

# 窗口最小尺寸默认值及设置页可调范围（宽度下限保证侧边栏 + 内容区基本可用）。
DEFAULT_MIN_WINDOW_WIDTH = 1024
DEFAULT_MIN_WINDOW_HEIGHT = 680
MIN_WINDOW_WIDTH_RANGE = (880, 1920)
MIN_WINDOW_HEIGHT_RANGE = (560, 1400)
# 最大宽高默认 0 表示跟随屏幕可用最大宽高；以下为屏幕尺寸不可用时的兜底上限。
DEFAULT_MAX_WINDOW_WIDTH = 0
DEFAULT_MAX_WINDOW_HEIGHT = 0
MAX_WINDOW_WIDTH_CAP = 7680
MAX_WINDOW_HEIGHT_CAP = 4320


def resolve_window_max_size(max_width: Any, max_height: Any, min_width: int, min_height: int,
                            screen_width: int, screen_height: int) -> tuple[int, int]:
    """解析窗口最大宽高：0/非法/超过屏幕时取屏幕可用尺寸，且不小于最小宽高。"""
    if screen_width >= min_width and screen_height >= min_height:
        upper_w, upper_h = screen_width, screen_height
    else:
        # 屏幕信息不可用（如离屏/无显示器）或小于最小窗口时使用兜底上限。
        upper_w, upper_h = MAX_WINDOW_WIDTH_CAP, MAX_WINDOW_HEIGHT_CAP

    def resolve(value: Any, lower: int, upper: int) -> int:
        try:
            v = int(value)
        except (TypeError, ValueError):
            v = 0
        if v <= 0 or v > upper:
            v = upper
        return max(lower, min(upper, v))

    return resolve(max_width, min_width, upper_w), resolve(max_height, min_height, upper_h)


def normalize_window_min_size(width: Any, height: Any) -> tuple[int, int]:
    """校验并夹取窗口最小宽高，非法值回退默认值。"""
    try:
        w = int(width)
    except (TypeError, ValueError):
        w = DEFAULT_MIN_WINDOW_WIDTH
    try:
        h = int(height)
    except (TypeError, ValueError):
        h = DEFAULT_MIN_WINDOW_HEIGHT
    w = max(MIN_WINDOW_WIDTH_RANGE[0], min(MIN_WINDOW_WIDTH_RANGE[1], w))
    h = max(MIN_WINDOW_HEIGHT_RANGE[0], min(MIN_WINDOW_HEIGHT_RANGE[1], h))
    return w, h


DEFAULT_CONFIG: dict[str, Any] = {
    "theme": "light",
    "last_tab": "generate",
    "geometry": "",
    "layout": {
        "sidebar_width": 244,
        "sidebar_collapsed": False,
        "nav_collapsed_groups": [],
        "hidden_nav_items": [],
    },
    "window": {
        "min_width": DEFAULT_MIN_WINDOW_WIDTH,
        "min_height": DEFAULT_MIN_WINDOW_HEIGHT,
        "max_width": DEFAULT_MAX_WINDOW_WIDTH,
        "max_height": DEFAULT_MAX_WINDOW_HEIGHT,
    },
    "recent_dirs": {},
    "default_output_dir": "",
    "generate": {
        "source_mode": "blank",
        "width": "600",
        "height": "600",
        "size_preset": "600 x 600",
        "strength": "24",
        "algorithm": 0,
        "luma_only": False,
    },
    "batch": {
        "operation": 0,
        "overwrite": False,
        "payload_template": "QcoreScanKit-{name}-{index}",
        "algorithm": 0,
        "generate_mode": 0,
        "width": "600",
        "height": "600",
        "strength": "24",
        "output_dir": "",
    },
    "api": {
        "url": "",
        "method": "GET",
        "pagination_mode": "auto",
        "start_page": "1",
        "page_size": "20",
        "max_pages": "0",
        "workers": "4",
        "page_param": "page",
        "page_size_param": "page_size",
        "timeout": "15",
        "max_images": "0",
        "total_pages_path": "",
        "total_count_path": "",
        "has_more_path": "",
        "data_path": "",
        "url_field": "",
        "separator": ",",
        "download_with_headers": False,
        "headers": "",
        "body_template": "{}",
    },
    "extract": {"mode": 0},
    "plugins": {"directories": [], "environment": {}},
    "update": {"auto_check": False},
    "blind": {},
    "attack": {"jpeg_quality": "0.9", "auto_extract": True},
    "console": {"history": []},
    "viewer": {"width": 0, "height": 0, "show_thumbs": True},
}


def default_config_path() -> Path:
    env = os.environ.get("QCORE_WATERMARK_GUI_CONFIG", "").strip()
    if env:
        return Path(env).expanduser()
    return Path.home() / ".qcore_watermark" / "gui_config.json"


class GuiConfig:
    """轻量 JSON 配置存储，读写失败不影响主界面运行。"""

    def __init__(self, path: Optional[str | Path] = None):
        self.path = Path(path).expanduser() if path else default_config_path()
        self.data: dict[str, Any] = copy.deepcopy(DEFAULT_CONFIG)
        self.load()

    def load(self) -> None:
        try:
            if self.path.exists():
                raw = json.loads(self.path.read_text(encoding="utf-8"))
                if isinstance(raw, dict):
                    merged = copy.deepcopy(DEFAULT_CONFIG)
                    for key, value in raw.items():
                        if isinstance(value, dict) and isinstance(merged.get(key), dict):
                            merged[key].update(value)
                        else:
                            merged[key] = value
                    self.data = merged
        except Exception:  # noqa: BLE001
            # 配置文件损坏时回退默认值，不打断启动
            self.data = copy.deepcopy(DEFAULT_CONFIG)

    def save(self) -> bool:
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.path.with_suffix(self.path.suffix + ".tmp")
            tmp.write_text(json.dumps(self.data, ensure_ascii=False, indent=2), encoding="utf-8")
            tmp.replace(self.path)
            return True
        except Exception:  # noqa: BLE001
            return False

    def get(self, key: str, default: Any = None) -> Any:
        value = self.data.get(key, default)
        return copy.deepcopy(value) if isinstance(value, (dict, list)) else value

    def set(self, key: str, value: Any, autosave: bool = False) -> None:
        self.data[key] = value
        if autosave:
            self.save()

    def section(self, name: str) -> dict[str, Any]:
        value = self.data.get(name)
        if not isinstance(value, dict):
            value = {}
            self.data[name] = value
        return value

    def update_section(self, name: str, **values: Any) -> None:
        self.section(name).update(values)

    def reset(self) -> None:
        self.data = copy.deepcopy(DEFAULT_CONFIG)
        self.save()

    # ------------------------------------------------------------------ 最近目录
    def recent_dir(self, kind: str = "image") -> str:
        recent = self.section("recent_dirs").get(kind)
        if isinstance(recent, list):
            for item in recent:
                try:
                    if item and Path(item).expanduser().exists():
                        return str(Path(item).expanduser())
                except OSError:
                    continue
        return ""

    def push_recent_dir(self, directory: str | Path, kind: str = "image") -> None:
        try:
            path = Path(directory).expanduser()
            if not path.exists():
                return
            if path.is_file():
                path = path.parent
            path = path.resolve()
        except OSError:
            return
        recent = self.section("recent_dirs")
        values = recent.get(kind)
        items = list(values) if isinstance(values, list) else []
        text = str(path)
        items = [item for item in items if item != text]
        items.insert(0, text)
        recent[kind] = items[:MAX_RECENT_DIRS]

    def clear_recent_dirs(self) -> None:
        self.data["recent_dirs"] = {}


_active_config: Optional[GuiConfig] = None


def set_active_config(config: Optional[GuiConfig]) -> None:
    global _active_config
    _active_config = config


def get_active_config() -> GuiConfig:
    global _active_config
    if _active_config is None:
        _active_config = GuiConfig()
    return _active_config
