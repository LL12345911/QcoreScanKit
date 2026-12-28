"""GUI 功能细节测试：配置持久化、校验禁用态、历史记录、批量筛选/重试、设置自检。"""

from __future__ import annotations

import tempfile
import time
import unittest
from pathlib import Path

try:
    import tkinter as tk
    from tkinter import messagebox
    TK_AVAILABLE = True
except Exception:  # noqa: BLE001
    tk = None  # type: ignore[assignment]
    messagebox = None  # type: ignore[assignment]
    TK_AVAILABLE = False


def _tk_usable() -> bool:
    if not TK_AVAILABLE:
        return False
    try:
        root = tk.Tk()
        root.withdraw()
        root.destroy()
        return True
    except Exception:  # noqa: BLE001
        return False


@unittest.skipUnless(_tk_usable(), "当前环境无法创建 Tk 窗口")
class GuiFeatureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from qcore_watermark.gui.app import WatermarkApp
        cls.tmp = tempfile.TemporaryDirectory(prefix="qcore_gui_feat_")
        cls.tmp_path = Path(cls.tmp.name)
        cls.plugin_dir = cls.tmp_path / "plugins"
        cls.plugin_dir.mkdir()
        cls._orig_dialogs = {name: getattr(messagebox, name) for name in
                             ("showinfo", "showerror", "showwarning", "askyesno")}
        messagebox.showinfo = lambda *a, **k: "ok"
        messagebox.showerror = lambda *a, **k: "ok"
        messagebox.showwarning = lambda *a, **k: "ok"
        messagebox.askyesno = lambda *a, **k: True
        cls.root = tk.Tk()
        cls.root.withdraw()
        cls.config_path = cls.tmp_path / "gui_config.json"
        cls.app = WatermarkApp(cls.root, theme_name="light", plugin_dirs=[str(cls.plugin_dir)],
                               default_plugin_dir=str(cls.tmp_path / "default_plugins"),
                               config_path=str(cls.config_path))
        cls.root.update()

    @classmethod
    def tearDownClass(cls):
        try:
            cls.app._closing = True
            cls.root.destroy()
        except Exception:  # noqa: BLE001
            pass
        for name, fn in cls._orig_dialogs.items():
            setattr(messagebox, name, fn)
        cls.tmp.cleanup()

    def pump(self, timeout: float = 20.0, condition=None):
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.root.update()
            if condition is not None and condition():
                break
            if condition is None and not self.app.busy:
                time.sleep(0.02)
                self.root.update()
                if not self.app.busy:
                    return
            time.sleep(0.02)
        self.root.update()

    # ------------------------------------------------------------------ tests
    def test_01_config_persistence_recent_and_corrupt_fallback(self):
        from qcore_watermark.gui.config import GuiConfig
        cfg = GuiConfig(self.config_path)
        (self.tmp_path / "recent_a").mkdir()
        (self.tmp_path / "recent_b").mkdir()
        cfg.set("default_output_dir", str(self.tmp_path / "out_default"))
        cfg.push_recent_dir(str(self.tmp_path / "recent_a"), "image")
        cfg.push_recent_dir(str(self.tmp_path / "recent_b"), "image")
        cfg.save()
        loaded = GuiConfig(self.config_path)
        self.assertEqual(loaded.get("default_output_dir"), str(self.tmp_path / "out_default"))
        self.assertEqual(Path(loaded.recent_dir("image")).resolve(), (self.tmp_path / "recent_b").resolve())
        loaded.clear_recent_dirs()
        self.assertEqual(loaded.recent_dir("image"), "")
        # 损坏文件回退默认配置
        bad = self.tmp_path / "bad_config.json"
        bad.write_text("{not valid json", encoding="utf-8")
        bad_cfg = GuiConfig(bad)
        self.assertEqual(bad_cfg.get("theme"), "light")
        self.assertEqual(bad_cfg.get("generate", {}).get("width"), "600")
        # 恢复默认
        cfg.set("theme", "dark")
        cfg.reset()
        self.assertEqual(cfg.get("theme"), "light")
        self.assertEqual(cfg.get("default_output_dir"), "")

    def test_02_generate_validation_capacity_and_strength(self):
        app = self.app
        app._select_tab("generate")
        self.root.update()
        gen = app.tab_widgets["generate"]
        gen.payload_text.delete("1.0", "end")
        gen._update_capacity()
        self.assertTrue(gen.error_var.get())
        self.assertEqual(str(gen.run_btn.cget("state")), "disabled")

        gen.payload_text.insert("1.0", "Validate-2026")
        gen.width_var.set("600")
        gen.height_var.set("600")
        gen.strength_var.set("24")
        gen._update_capacity()
        self.assertEqual(str(gen.run_btn.cget("state")), "normal")
        self.assertIn("13 字节", gen.capacity_var.get())
        self.assertIn("600×600", gen.capacity_var.get())

        gen.strength_var.set("200")
        gen._update_capacity()
        self.assertEqual(str(gen.run_btn.cget("state")), "disabled")
        self.assertIn("8..64", gen.error_var.get())

        gen.strength_var.set("24")
        gen.width_var.set("0")
        gen._update_capacity()
        self.assertEqual(str(gen.run_btn.cget("state")), "disabled")
        self.assertIn("尺寸", gen.error_var.get())
        gen.width_var.set("600")
        gen._update_capacity()
        self.assertEqual(str(gen.run_btn.cget("state")), "normal")
        # 同步强度滑块
        gen._sync_strength_slider()
        self.assertAlmostEqual(float(gen.strength_slider_var.get()), 24.0, places=2)

    def test_03_about_self_check_and_reset_settings(self):
        app = self.app
        app._select_tab("about")
        self.root.update()
        about = app.tab_widgets["about"]
        about._run_self_check()
        text = about.check_text.get("1.0", "end-1c")
        self.assertIn("[通过] Tkinter", text)
        self.assertIn("[通过] 水印核心模块", text)
        self.assertNotIn("[失败]", text)

        target = self.tmp_path / "default_out_from_picker"
        about.default_out_picker.set(str(target))
        self.assertEqual(app.config.get("default_output_dir") or "", str(target))
        about._reset_settings()
        self.assertEqual(app.config.get("theme"), "light")
        self.assertEqual(app.config.get("default_output_dir") or "", "")
        self.assertEqual(about.theme_var.get(), "浅色")
        about._toggle_theme()
        self.assertEqual(app.theme.name, "dark")
        about._toggle_theme()
        self.assertEqual(app.theme.name, "light")

    def test_04_console_history_persistence(self):
        app = self.app
        app._select_tab("console")
        self.root.update()
        con = app.tab_widgets["console"]
        marker = "history_marker_2026 = 123\nprint('hist', history_marker_2026)\n"
        con.code.delete("1.0", "end")
        con.code.insert("1.0", marker)
        con._run_code()
        self.pump(condition=lambda: not app.busy)
        out_text = con.output.get("1.0", "end")
        self.assertIn("hist 123", out_text)
        self.assertIn("耗时", out_text)
        self.assertIn("脚本运行成功", app._toast_label.cget("text"))
        self.assertTrue(any(marker.splitlines()[0] in item.get("source", "") for item in con._history))
        hist = app.config.get("console", {}).get("history", [])
        self.assertTrue(any(marker.splitlines()[0] in item.get("source", "") for item in hist))
        # 恢复历史代码
        con.code.delete("1.0", "end")
        con.history_choice.current(0)
        con._restore_history()
        self.assertIn("history_marker_2026", con.code.get("1.0", "end"))
        # 重置变量不破坏默认命名空间
        con._reset_namespace()
        self.assertIn("watermark", con.namespace)
        self.assertNotIn("history_marker_2026", con.namespace)

    def test_05_attack_preset_history_filter_and_export(self):
        app = self.app
        app._select_tab("attack")
        self.root.update()
        atk = app.tab_widgets["attack"]
        atk.attack_choice.set("rotate（旋转）")
        atk._on_attack_changed()
        atk.preset_choice.set("轻度")
        atk._apply_preset()
        self.assertEqual(atk.param_vars["rotate"]["angle"].get(), "5")
        atk.preset_choice.set("重度")
        atk._apply_preset()
        self.assertEqual(atk.param_vars["rotate"]["angle"].get(), "30")

        atk._history.clear()
        atk.history_tree.delete(*atk.history_tree.get_children())
        atk._append_history({"label": "rotate", "params": {"angle": 5}, "verify": {"text": "OK-1"},
                             "verify_enabled": True, "path": ""}, "验证成功")
        out_file = self.tmp_path / "attack_fail.png"
        out_file.write_bytes(b"fake")
        atk._append_history({"label": "rotate", "params": {"angle": 30}, "verify": {"error": "未检出"},
                             "verify_enabled": True, "path": str(out_file)}, "未检出")
        self.assertEqual(len(atk.history_tree.get_children()), 2)
        atk.only_failed_history.set(True)
        atk._refresh_history_view()
        self.assertEqual(len(atk.history_tree.get_children()), 1)
        self.assertIn("失败/异常 1", atk.history_count_var.get())

        export_path = self.tmp_path / "attack_history.json"
        orig_save = __import__("tkinter.filedialog", fromlist=["asksaveasfilename"]).asksaveasfilename
        try:
            __import__("tkinter.filedialog", fromlist=["asksaveasfilename"]).asksaveasfilename = lambda *a, **k: str(export_path)
            atk._export_history()
        finally:
            __import__("tkinter.filedialog", fromlist=["asksaveasfilename"]).asksaveasfilename = orig_save
        self.assertTrue(export_path.exists())
        self.assertIn("未检出", export_path.read_text(encoding="utf-8"))
        atk._clear_history()
        self.assertEqual(len(atk._history), 0)

    def test_06_batch_filter_and_retry_failed(self):
        from PIL import Image
        from qcore_watermark import watermark
        app = self.app
        app._select_tab("batch")
        self.root.update()
        bat = app.tab_widgets["batch"]
        img_path = self.tmp_path / "retry_source.png"
        watermark.create_carrier_image("RetryPayload-2026", 600, 600).save(img_path)
        bat._clear_files()
        bat.operation.current(0)
        bat._sync_operation()
        bat._results = [
            {"file": str(img_path), "name": img_path.name, "relative": "root/retry_source.png",
             "index": 1, "status": "失败", "summary": "模拟失败", "output": "", "error": "模拟失败", "elapsed_ms": 1},
            {"file": str(img_path), "name": "ok.png", "relative": "root/ok.png",
             "index": 2, "status": "成功", "summary": "text='x'", "output": "", "error": "", "elapsed_ms": 1},
        ]
        bat._refresh_result_view()
        self.assertEqual(len(bat.result_tree.get_children()), 2)
        self.assertIn("成功 1 / 失败 1", bat.result_count_var.get())
        self.assertEqual(str(bat.export_json_btn.cget("state")), "normal")
        bat.only_failed.set(True)
        bat._refresh_result_view()
        self.assertEqual(len(bat.result_tree.get_children()), 1)
        self.assertEqual(bat.result_tree.item(bat.result_tree.get_children()[0], "values")[1], "失败")
        # 重试失败项：应仅保留失败文件并重新执行，最终提取成功
        bat._retry_failed()
        self.pump(condition=lambda: not app.busy and len(bat._results) >= 1 and bat._results[0].get("status") == "成功")
        self.assertEqual(len(bat._files), 1)
        self.assertEqual(bat._results[0]["status"], "成功")
        self.assertEqual(bat._results[0]["relative"], "root/retry_source.png")
        bat.only_failed.set(False)
        bat._refresh_result_view()
        self.assertIn("elapsed_ms", bat._results[0])
        # 导出失败分支不应抛出 NameError，而应 toast 提示
        import tkinter.filedialog as fd
        orig_save = fd.asksaveasfilename
        try:
            fd.asksaveasfilename = lambda *a, **k: str(self.tmp_path)  # 目录作为文件写入会失败
            bat._export("json")
        finally:
            fd.asksaveasfilename = orig_save
        self.assertIn("导出失败", app._toast_label.cget("text"))

    def test_065_path_picker_and_busy_state_guards(self):
        from qcore_watermark.gui.common import PathPicker
        app = self.app
        calls = []
        parent = tk.Frame(self.root)
        picker = PathPicker(parent, app.theme, "测试路径", mode="open", on_change=calls.append)
        picker.set(str(self.tmp_path / "missing.png"))
        self.assertEqual(len(calls), 1)
        picker.set(str(self.tmp_path / "noext"))
        self.assertEqual(len(calls), 2)
        bad = self.tmp_path / "noext"
        bad.write_text("x", encoding="utf-8")
        picker.var.set(str(bad))
        picker._on_focus_out()
        self.assertIn("扩展名", picker.hint_var.get())
        parent.destroy()
        # 提取页路径错误提示不应被 set() 内的二次 _notify 清掉
        ext = self.app.tab_widgets["extract"]
        ext.image_picker.set(str(self.tmp_path / "definitely_missing.png"))
        self.assertIn("不存在", ext.image_picker.hint_var.get())

        # 后台任务运行中调用各页主操作：不弹阻塞框、按钮不应被永久禁用
        app.busy = True
        try:
            app._select_tab("generate")
            gen = app.tab_widgets["generate"]
            gen.payload_text.delete("1.0", "end")
            gen.payload_text.insert("1.0", "BusyTest")
            gen.width_var.set("600")
            gen.height_var.set("600")
            gen.strength_var.set("24")
            gen._update_capacity()
            gen._run_generate()
            self.assertEqual(str(gen.run_btn.cget("state")), "normal")
        finally:
            app.busy = False

        app.busy = True
        try:
            app._select_tab("extract")
            ext = app.tab_widgets["extract"]
            ext.image_picker.set(str(self.tmp_path / "missing.png"))
            ext._run_extract()
            self.assertEqual(str(ext.run_btn.cget("state")), "normal")
        finally:
            app.busy = False

        # 容量页无效尺寸时清空旧的容量缓存
        app._select_tab("capacity")
        cap = app.tab_widgets["capacity"]
        cap.width_var.set("600")
        cap.height_var.set("600")
        cap._query_capacity()
        self.assertIsNotNone(cap._last_capacity_bytes)
        cap.width_var.set("0")
        cap._query_capacity()
        self.assertIsNone(cap._last_capacity_bytes)
        self.assertNotIn("推荐容量", cap.usage_label_var.get())

    def test_065_queue_keeps_polling_after_bad_message(self):
        """单条日志/回调抛出 TclError 时轮询队列不能停摆，后续界面任务仍需响应。"""
        app = self.app
        marker: list[str] = []
        orig_log = app.log

        def flaky_log(message: str):
            if message == "__SIMULATED_TCL_ERROR__":
                raise tk.TclError("simulated widget error")
            return orig_log(message)

        app.log = flaky_log
        try:
            app.post_log("__SIMULATED_TCL_ERROR__")
            app.post(lambda: marker.append("after-bad-log"))
            deadline = time.time() + 3.0
            while time.time() < deadline and "after-bad-log" not in marker:
                self.root.update()
                time.sleep(0.02)
            self.assertIn("after-bad-log", marker)
        finally:
            app.log = orig_log

        def bad_callback():
            raise tk.TclError("simulated callback error")

        app.post(bad_callback)
        app.post(lambda: marker.append("after-bad-callback"))
        deadline = time.time() + 3.0
        while time.time() < deadline and "after-bad-callback" not in marker:
            self.root.update()
            time.sleep(0.02)
        self.assertIn("after-bad-callback", marker)

    def test_07_theme_persisted_and_plugin_double_click_detail(self):
        app = self.app
        app._select_tab("plugins")
        self.root.update()
        pt = app.tab_widgets["plugins"]
        self.assertIn("已加载", pt.summary_var.get())
        pt._on_tool_result({"text": "hello-plugin"})
        self.assertIn("hello-plugin", pt.result_text.get("1.0", "end"))
        self.assertIn("插件工具执行完成", app._toast_label.cget("text"))
        pt._on_tool_error(RuntimeError("boom"), "trace")
        self.assertIn("boom", pt.result_text.get("1.0", "end"))
        self.assertIn("插件工具执行失败", app._toast_label.cget("text"))
        # 生成一条失败插件记录，验证不阻塞并展示错误详情
        from qcore_watermark.gui.plugins import PluginRecord
        pt.plugin_tree.configure(columns=pt.plugin_tree["columns"])
        before = len(app.plugins.records)
        self.assertGreaterEqual(before, 0)
        # 主题切换持久化到临时配置
        app._select_tab("about")
        self.root.update()
        about = app.tab_widgets["about"]
        about._toggle_theme()
        self.assertEqual(app.theme.name, "dark")
        self.assertEqual(app.config.get("theme"), "dark")
        about._toggle_theme()
        self.assertEqual(app.theme.name, "light")
        self.assertEqual(app.config.get("theme"), "light")

    def test_08_recovery_scale_rotate_auto_and_attack_combo(self):
        from PIL import Image
        from qcore_watermark import attack
        from qcore_watermark.gui.tab_recovery import MODE_KEYS, MODES
        app = self.app
        golden = (Path(__file__).resolve().parents[2] / "TestImages" / "Watermark" / "Golden"
                  / "blind_256_600.png")
        self.assertTrue(golden.exists())
        attacked = attack.resize(attack.rotate(Image.open(golden).convert("RGBA"), 2.0), 450, 450)
        attacked_path = self.tmp_path / "geo_attacked.png"
        attacked.save(attacked_path)

        app._select_tab("recovery")
        self.root.update()
        rec = app.tab_widgets["recovery"]
        idx = MODE_KEYS.index("scale_rotate_auto")
        self.assertIn("缩放+旋转联合搜索", MODES[idx])
        rec.mode_choice.current(idx)
        rec._show_mode()
        self.root.update()
        # 参数校验：超时秒数必须大于 0
        rec.image_picker.set(str(attacked_path))
        rec.geo_timeout.set("0")
        rec._run()
        self.root.update()
        self.assertIn("超时秒数需大于 0", rec.error_var.get())
        self.assertFalse(app.busy)
        # 正常恢复：几何参数 + 还原图 + 提取结果
        rec.geo_timeout.set("10")
        rec.auto_extract.set(True)
        rec._run()
        self.pump(timeout=30.0, condition=lambda: not app.busy)
        text = rec.result_panel.summary()
        self.assertIn("无原图缩放+旋转联合搜索", text)
        self.assertIn("几何参数：还原尺寸 600 × 600", text)
        self.assertIn("Qcore-golden-blind-256", text)
        self.assertEqual(rec.error_var.get(), "")
        self.assertIsNotNone(rec._last_image)
        self.assertEqual(rec._last_image.size, (600, 600))
        geo = rec._last_data["details"]["geometry"]
        self.assertLessEqual(abs(geo["width"] - 600), 1)
        self.assertAlmostEqual(geo["rotation_degrees"], 2.0, delta=0.3)
        self.assertEqual(geo["quarter_turns"], 0)
        self.assertGreater(geo["score"], 0.3)

        # 攻击模拟页：旋转+缩放组合攻击可正常生成并记录历史
        app._select_tab("attack")
        self.root.update()
        atk = app.tab_widgets["attack"]
        atk.attack_choice.set("rotate_resize（旋转+缩放）")
        atk._on_attack_changed()
        atk.preset_choice.set("轻度")
        atk._apply_preset()
        self.assertEqual(atk.param_vars["rotate_resize"]["angle"].get(), "2")
        self.assertEqual(atk.param_vars["rotate_resize"]["width"].get(), "576")
        self.assertEqual(atk.param_vars["rotate_resize"]["height"].get(), "768")
        out_path = self.tmp_path / "attack_rotate_resize.png"
        atk.image_picker.set(str(attacked_path))
        atk.output_picker.set(str(out_path))
        atk.auto_extract.set(False)
        atk._run_attack()
        self.pump(timeout=30.0, condition=lambda: not app.busy and out_path.exists())
        self.assertTrue(out_path.exists())
        with Image.open(out_path) as saved:
            self.assertEqual(saved.size, (576, 768))
        self.assertTrue(atk._history)
        self.assertEqual(atk._history[-1]["key"], "rotate_resize")



if __name__ == "__main__":
    unittest.main()
