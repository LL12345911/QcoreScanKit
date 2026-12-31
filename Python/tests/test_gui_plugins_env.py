"""插件中心：自定义插件目录与环境变量配置测试。"""

import json
import os
import unittest
from pathlib import Path

from tests._qt_helpers import close_app, make_app, qt_available
from qcore_watermark.gui.config import GuiConfig


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiPluginsEnvTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_plugin_env_")

    @classmethod
    def tearDownClass(cls):
        try:
            cls.app.plugins.restore_environment()
        finally:
            close_app(cls.qt_app, cls.app, cls.tmp)

    def tearDown(self):
        # 清理测试设置的环境变量与自定义目录，避免影响其他用例
        self.app.plugins.set_environment({})
        for directory in list(self.app.plugins.configured_dirs()):
            self.app.plugins.remove_configured_dir(directory)
        self.app.plugins.save_configuration()
        self.app.plugins.load_all()
        self.qt_app.processEvents()

    def test_custom_plugin_dir_and_environment_persist_and_reload(self):
        custom_dir = self.tmp_path / "custom_plugins"
        custom_dir.mkdir(exist_ok=True)
        (custom_dir / "env_plugin.py").write_text(
            "import os\n"
            "def register(api):\n"
            "    def read_env(a):\n"
            "        return {'text': os.environ.get('QCORE_PLUGIN_TEST_TOKEN', '') + '|' + "
            "a.get_env('QCORE_PLUGIN_TEST_TOKEN', 'missing')}\n"
            "    def read_key(a):\n"
            "        return {'text': str(a.environment.get('QCORE_PLUGIN_TEST_TOKEN', ''))}\n"
            "    api.register_tool('读取插件环境', read_env, group='测试')\n"
            "    api.register_tool('读取环境字典', read_key, group='测试')\n",
            encoding="utf-8",
        )
        self.app._select_tab("plugins")
        self.qt_app.processEvents()
        tab = self.app.tab_instances["plugins"]
        self.app.plugins.add_configured_dir(custom_dir)
        self.app.plugins.save_configuration()
        tab.refresh()
        self.assertEqual(tab.extra_dir_tree.topLevelItemCount(), 1)
        self.assertIn(str(custom_dir.resolve()), tab.extra_dir_tree.topLevelItem(0).text(0))

        tab.env_edit.setPlainText("QCORE_PLUGIN_TEST_TOKEN=token-123\n# comment\n")
        tab._save_environment()
        record = next((r for r in self.app.plugins.records if r.name == "env_plugin"), None)
        self.assertIsNotNone(record)
        self.assertIsNone(record.error)
        self.assertEqual(os.environ.get("QCORE_PLUGIN_TEST_TOKEN"), "token-123")
        tools = [t for t in self.app.plugins.tools if t.plugin_name == "env_plugin"]
        self.assertEqual(len(tools), 2)
        by_name = {t.name: t for t in tools}
        self.assertEqual(self.app.plugins.run_tool(by_name["读取插件环境"]), {"text": "token-123|token-123"})
        self.assertEqual(self.app.plugins.run_tool(by_name["读取环境字典"]), {"text": "token-123"})

        raw = json.loads(Path(self.app.config.path).read_text(encoding="utf-8"))
        self.assertEqual(raw["plugins"]["directories"], [str(custom_dir.resolve())])
        self.assertEqual(raw["plugins"]["environment"], {"QCORE_PLUGIN_TEST_TOKEN": "token-123"})
        reloaded_config = GuiConfig(self.app.config.path)
        reloaded_plugins = reloaded_config.section("plugins")
        self.assertEqual(reloaded_plugins["directories"], [str(custom_dir.resolve())])
        self.assertEqual(reloaded_plugins["environment"], {"QCORE_PLUGIN_TEST_TOKEN": "token-123"})

        # 非法环境变量行被拒绝且不覆盖已有配置
        tab.env_edit.setPlainText("NOT_VALID_LINE")
        tab._save_environment()
        self.assertIn("KEY=VALUE", tab.result_text.toPlainText())
        self.assertEqual(self.app.plugins.environment.get("QCORE_PLUGIN_TEST_TOKEN"), "token-123")

        # 新建同配置的窗口应恢复自定义目录与环境变量
        from PySide6.QtWidgets import QApplication
        from qcore_watermark.gui.app import WatermarkApp
        QApplication.instance() or QApplication([])
        second = WatermarkApp(
            None, theme_name="light", plugin_dirs=[],
            default_plugin_dir=str(self.tmp_path / "default_plugins2"),
            config_path=str(self.app.config.path),
        )
        try:
            self.assertEqual(second.plugins.configured_dirs(), [custom_dir.resolve()])
            self.assertEqual(second.plugins.environment, {"QCORE_PLUGIN_TEST_TOKEN": "token-123"})
        finally:
            second.plugins.restore_environment()
            second._closing = True
            second.close()
            self.qt_app.processEvents()

        # 界面移除自定义目录：不删除文件，配置清空
        item = tab.extra_dir_tree.topLevelItem(0)
        tab.extra_dir_tree.setCurrentItem(item)
        tab._remove_plugin_dir()
        self.assertEqual(self.app.plugins.configured_dirs(), [])
        self.assertTrue((custom_dir / "env_plugin.py").exists())
        raw = json.loads(Path(self.app.config.path).read_text(encoding="utf-8"))
        self.assertEqual(raw["plugins"]["directories"], [])

        # 清空环境变量恢复原进程环境
        tab.env_edit.setPlainText("")
        tab._save_environment()
        self.assertEqual(self.app.plugins.environment, {})
        self.assertNotIn("QCORE_PLUGIN_TEST_TOKEN", os.environ)


if __name__ == "__main__":
    unittest.main()
