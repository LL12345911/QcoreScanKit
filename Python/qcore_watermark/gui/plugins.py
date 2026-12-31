"""图形界面的开放插件系统：插件目录、钩子、自定义工具与自定义页签（PySide6）。"""

from __future__ import annotations

import importlib.util
import os
import sys
import traceback
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Optional

from .. import attack, blind, recovery, watermark

HOOK_EVENTS = ("image_loaded", "result", "task_started", "task_finished", "app_ready")


@dataclass
class PluginRecord:
    name: str
    path: Path
    module: Any = None
    description: str = ""
    error: Optional[str] = None


@dataclass
class ToolInfo:
    name: str
    callback: Callable[["PluginAPI"], Any]
    description: str = ""
    group: str = "插件"
    plugin_name: str = ""


@dataclass
class TabInfo:
    title: str
    factory: Callable[[Any, "PluginAPI"], Any]
    description: str = ""
    plugin_name: str = ""


@dataclass
class PluginAPI:
    """传递给插件的公开 API。

    插件入口：在插件文件中定义 `register(api)`，可调用：
    - `api.register_tool(name, callback, description="", group="插件")`
    - `api.register_tab(title, factory, description="")`
    - `api.register_hook(event, callback)`，事件见 `HOOK_EVENTS`
    - `api.current_image_path` / `api.log(text)` / `api.refresh()` / `api.root`
    - `api.watermark` / `api.blind` / `api.attack` / `api.recovery`
    注意：工具 callback 在后台线程执行，只做计算与文件处理，不要直接操作 Qt 控件；
    需要更新界面时返回文本/字典/图片，或通过 api.log / api.refresh 投递到主线程。
    页签 factory 在主线程构建，可使用任意 PySide6 控件；参数 parent 为页签容器。
    """

    manager: "PluginManager"
    plugin_name: str = ""

    def __init__(self, manager: "PluginManager", plugin_name: str):
        self.manager = manager
        self.plugin_name = plugin_name
        self.watermark_module = watermark
        self.blind_module = blind
        self.attack_module = attack
        self.recovery_module = recovery
        self.watermark = watermark
        self.blind = blind
        self.attack = attack
        self.recovery = recovery

    @property
    def root(self):
        app = self.manager.app
        return getattr(app, "root", app)

    @property
    def current_image_path(self) -> Optional[str]:
        return self.manager.app.current_image_path

    def log(self, message: str) -> None:
        text = f"[插件:{self.plugin_name}] {message}"
        app = self.manager.app
        if hasattr(app, "post_log"):
            app.post_log(text)
        elif hasattr(app, "log"):
            app.log(text)

    def refresh(self) -> None:
        app = self.manager.app
        if hasattr(app, "post"):
            app.post(app.refresh_plugins_ui)
        elif hasattr(app, "refresh_plugins_ui"):
            app.refresh_plugins_ui()

    def register_tool(self, name: str, callback: Callable[["PluginAPI"], Any],
                      description: str = "", group: str = "插件") -> None:
        if not callable(callback):
            raise TypeError("register_tool 的 callback 必须可调用")
        self.manager.tools.append(ToolInfo(
            name=str(name), callback=callback, description=description,
            group=str(group), plugin_name=self.plugin_name,
        ))

    def register_tab(self, title: str, factory: Callable[[Any, "PluginAPI"], Any],
                     description: str = "") -> None:
        if not callable(factory):
            raise TypeError("register_tab 的 factory 必须可调用")
        self.manager.tabs.append(TabInfo(
            title=str(title), factory=factory, description=description,
            plugin_name=self.plugin_name,
        ))

    def register_hook(self, event: str, callback: Callable[..., Any]) -> None:
        if event not in HOOK_EVENTS:
            raise ValueError(f"未知钩子事件：{event}；可用事件：{', '.join(HOOK_EVENTS)}")
        if not callable(callback):
            raise TypeError("register_hook 的 callback 必须可调用")
        self.manager.hooks.setdefault(event, []).append((self.plugin_name, callback))

    @property
    def environment(self) -> dict[str, str]:
        """插件中心配置的自定义环境变量副本。"""
        return self.manager.environment

    def get_env(self, key: str, default: str = "") -> str:
        """读取插件环境变量：优先配置值，其次 os.environ，最后默认值。"""
        text_key = str(key)
        env = self.manager.environment
        if text_key in env:
            return env[text_key]
        return os.environ.get(text_key, default)


class PluginManager:
    """扫描并加载插件，维护注册的工具、页签与钩子。"""

    def __init__(self, app, extra_dirs: Optional[list[str]] = None,
                 default_dir: Optional[str] = None):
        self.app = app
        self.extra_dirs: list[Path] = []
        self.records: list[PluginRecord] = []
        self.manual_files: list[Path] = []
        self.tools: list[ToolInfo] = []
        self.tabs: list[TabInfo] = []
        self.hooks: dict[str, list[tuple[str, Callable[..., Any]]]] = {e: [] for e in HOOK_EVENTS}
        self._counter = 0
        default_path = (Path(default_dir).expanduser() if default_dir
                        else Path.home() / ".qcore_watermark" / "plugins")
        self.default_dir = default_path
        self._cli_dirs = [Path(str(item)).expanduser() for item in (extra_dirs or []) if str(item).strip()]
        self._env_dirs = self._read_env_dirs()
        self._configured_dirs: list[Path] = []
        self._environment: dict[str, str] = {}
        self._managed_env_original: dict[str, Optional[str]] = {}
        self._load_plugin_config()
        self._rebuild_directories()
        self._apply_environment()

    @staticmethod
    def _read_env_dirs() -> list[Path]:
        result: list[Path] = []
        env = os.environ.get("QCORE_WATERMARK_PLUGIN_DIR", "")
        for item in env.split(os.pathsep):
            if item.strip():
                result.append(Path(item).expanduser())
        return result

    def _config_section(self) -> dict[str, Any]:
        config = getattr(self.app, "config", None)
        if config is None or not hasattr(config, "section"):
            return {}
        try:
            section = config.section("plugins")
        except Exception:  # noqa: BLE001
            return {}
        return section if isinstance(section, dict) else {}

    def _load_plugin_config(self) -> None:
        section = self._config_section()
        directories = section.get("directories")
        if isinstance(directories, list):
            for item in directories:
                if not isinstance(item, str) or not item.strip():
                    continue
                path = Path(item).expanduser()
                if path not in self._configured_dirs:
                    self._configured_dirs.append(path)
        environment = section.get("environment")
        if isinstance(environment, dict):
            for key, value in environment.items():
                if isinstance(key, str) and key.strip() and isinstance(value, (str, int, float, bool)):
                    self._environment[key.strip()] = str(value)

    def _rebuild_directories(self) -> None:
        dirs: list[Path] = [self.default_dir, *self._env_dirs, *self._configured_dirs, *self._cli_dirs]
        seen: set[str] = set()
        self.extra_dirs = []
        for d in dirs:
            key = str(d.resolve()) if d.exists() else str(d)
            if key not in seen:
                seen.add(key)
                self.extra_dirs.append(d)

    @property
    def directories(self) -> list[Path]:
        return list(self.extra_dirs)

    def configured_dirs(self) -> list[Path]:
        """用户在插件中心自定义并持久化的额外插件目录。"""
        return list(self._configured_dirs)

    @property
    def environment(self) -> dict[str, str]:
        return dict(self._environment)

    def add_configured_dir(self, path: Path | str) -> Path:
        target = Path(path).expanduser()
        try:
            resolved = target.resolve()
        except OSError as exc:
            raise ValueError(f"插件目录无效：{path}") from exc
        if not resolved.is_dir():
            raise ValueError(f"插件目录不存在或不是文件夹：{resolved}")
        if resolved not in [p.resolve() for p in self._configured_dirs if p.exists()]:
            self._configured_dirs.append(resolved)
            self._rebuild_directories()
        return resolved

    def remove_configured_dir(self, path: Path | str) -> bool:
        try:
            target = Path(path).expanduser().resolve()
        except OSError:
            return False
        remaining = []
        removed = False
        for item in self._configured_dirs:
            try:
                same = item.resolve() == target
            except OSError:
                same = False
            if same:
                removed = True
            else:
                remaining.append(item)
        if removed:
            self._configured_dirs = remaining
            self._rebuild_directories()
        return removed

    def set_environment(self, values: dict[str, Any]) -> None:
        clean: dict[str, str] = {}
        for raw_key, raw_value in values.items():
            key = str(raw_key).strip()
            if not key or "=" in key or "\x00" in key:
                raise ValueError(f"环境变量名无效：{raw_key!r}")
            if "\x00" in str(raw_value):
                raise ValueError(f"环境变量 {key} 的值不能包含 NUL 字符")
            clean[key] = str(raw_value)
        self._environment = clean
        self._apply_environment()

    def _apply_environment(self) -> None:
        for key in list(self._managed_env_original):
            if key not in self._environment:
                original = self._managed_env_original.pop(key)
                if original is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = original
        for key, value in self._environment.items():
            if key not in self._managed_env_original:
                self._managed_env_original[key] = os.environ.get(key)
            os.environ[key] = value

    def restore_environment(self) -> None:
        """恢复自定义插件环境变量接管前的进程环境（关闭应用/测试清理时使用）。"""
        for key, original in list(self._managed_env_original.items()):
            if original is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = original
        self._managed_env_original.clear()

    def save_configuration(self) -> None:
        """把自定义插件目录与环境变量持久化到 GUI 配置。"""
        config = getattr(self.app, "config", None)
        if config is None or not hasattr(config, "update_section"):
            return
        config.update_section(
            "plugins",
            directories=[str(p) for p in self._configured_dirs],
            environment=dict(self._environment),
        )
        if hasattr(config, "save"):
            config.save()

    def reset_configuration(self) -> None:
        """清空自定义插件目录与环境变量，恢复默认插件环境并重新加载插件。"""
        self._configured_dirs = []
        self._environment = {}
        self._apply_environment()
        self._rebuild_directories()
        self.load_all()

    def api_for(self, plugin_name: str) -> PluginAPI:
        return PluginAPI(self, plugin_name)

    def load_all(self) -> list[PluginRecord]:
        # 环境变量或插件目录可能被外部修改，每次加载前同步一次。
        self._env_dirs = self._read_env_dirs()
        self._rebuild_directories()
        self._apply_environment()
        self.tools.clear()
        self.tabs.clear()
        for event in self.hooks:
            self.hooks[event].clear()
        for record in self.records:
            module_name = getattr(record.module, "__name__", "")
            if module_name.startswith("qcore_wm_plugin_"):
                sys.modules.pop(module_name, None)
        self.records.clear()
        seen_paths: set[str] = set()
        for directory in self.directories:
            try:
                directory.mkdir(parents=True, exist_ok=True)
            except OSError:
                pass
            if not directory.exists():
                continue
            for path in sorted(directory.glob("*.py")):
                if path.name.startswith("_"):
                    continue
                key = str(path.resolve())
                if key in seen_paths:
                    continue
                seen_paths.add(key)
                self.load_file(path, reloading=True)
        for path in list(self.manual_files):
            if not path.exists():
                continue
            key = str(path.resolve())
            if key in seen_paths:
                continue
            seen_paths.add(key)
            self.load_file(path, reloading=True)
        if hasattr(self.app, "log"):
            self.app.log(f"插件加载完成：{len(self.records)} 个文件，"
                         f"{sum(1 for r in self.records if r.error is None)} 个成功，"
                         f"{len(self.tools)} 个工具，{len(self.tabs)} 个页签")
        return list(self.records)

    def load_file(self, path: Path, reloading: bool = False) -> PluginRecord:
        path = Path(path).expanduser().resolve()
        record = PluginRecord(name=path.stem, path=path)
        self._counter += 1
        module_name = f"qcore_wm_plugin_{path.stem}_{self._counter}"
        try:
            spec = importlib.util.spec_from_file_location(module_name, str(path))
            if spec is None or spec.loader is None:
                raise ImportError(f"无法创建插件模块：{path}")
            module = importlib.util.module_from_spec(spec)
            sys.modules[module_name] = module
            spec.loader.exec_module(module)
            record.module = module
            description = str(getattr(module, "__doc__", "") or "").strip().splitlines()
            record.description = description[0] if description else ""
            api = PluginAPI(self, path.stem)
            if hasattr(module, "register"):
                module.register(api)
            elif hasattr(module, "PLUGIN") and callable(getattr(module, "PLUGIN")):
                module.PLUGIN(api)
            else:
                record.error = "插件缺少 register(api) 入口"
        except Exception as exc:  # noqa: BLE001
            record.error = f"{type(exc).__name__}: {exc}"
            if hasattr(self.app, "log"):
                self.app.log(f"插件加载失败 {path.name}：{record.error}\n{traceback.format_exc()}")
        self.records.append(record)
        if not reloading and hasattr(self.app, "refresh_plugins_ui"):
            self.app.refresh_plugins_ui()
        return record

    def emit(self, event: str, *args, **kwargs) -> None:
        for plugin_name, callback in list(self.hooks.get(event, [])):
            try:
                callback(*args, **kwargs)
            except Exception as exc:  # noqa: BLE001
                if hasattr(self.app, "log"):
                    self.app.log(f"[插件:{plugin_name}] 钩子 {event} 执行失败：{exc}")

    def run_tool(self, tool: ToolInfo) -> Any:
        api = PluginAPI(self, tool.plugin_name)
        return tool.callback(api)

    def add_manual_file(self, path: Path) -> None:
        resolved = Path(path).expanduser().resolve()
        if resolved not in self.manual_files:
            self.manual_files.append(resolved)

    def is_managed_path(self, path: Path) -> bool:
        """判断插件文件是否位于插件目录内（卸载时可删除文件）。"""
        try:
            resolved = Path(path).expanduser().resolve()
        except OSError:
            return False
        for directory in self.directories:
            try:
                resolved.relative_to(directory.resolve())
                return True
            except (OSError, ValueError):
                continue
        return False

    def uninstall_record(self, record: PluginRecord) -> dict[str, Any]:
        """卸载插件并重新加载列表。

        插件目录内的 .py 文件会被删除；手动添加的外部文件仅从已加载列表移除，
        不删除原文件。返回卸载结果供界面提示。
        """
        if not isinstance(record, PluginRecord):
            raise TypeError("record 必须是 PluginRecord")
        raw_path = Path(record.path).expanduser()
        try:
            path = raw_path.resolve()
        except OSError:
            path = raw_path
        managed = self.is_managed_path(path)
        removed_file = False
        if managed and path.exists():
            if not path.is_file():
                raise OSError(f"插件路径不是文件：{path}")
            path.unlink()
            removed_file = True
            cache_dir = path.parent / "__pycache__"
            if cache_dir.is_dir():
                for pyc in cache_dir.glob(f"{path.stem}.*.pyc"):
                    try:
                        pyc.unlink()
                    except OSError:
                        pass
        self.manual_files = [
            p for p in self.manual_files
            if p.expanduser().resolve() != path
        ]
        self.load_all()
        return {
            "name": record.name,
            "path": str(path),
            "managed": managed,
            "removed_file": removed_file,
        }

    def install_example(self) -> Path:
        self.default_dir.mkdir(parents=True, exist_ok=True)
        target = self.default_dir / "example_plugin.py"
        target.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        return target


EXAMPLE_PLUGIN_SOURCE = '''"""QcoreScanKit 水印 GUI 示例插件。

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
            "text": f"当前图片：{path}\\n尺寸：{img.width} × {img.height}\\n模式：{img.mode}",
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
'''
