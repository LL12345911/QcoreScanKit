"""GUI 冒烟测试：需要本机可创建 Tk 窗口，否则自动跳过。"""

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
class GuiSmokeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from qcore_watermark.gui.app import WatermarkApp
        cls.tmp = tempfile.TemporaryDirectory(prefix="qcore_gui_test_")
        cls.tmp_path = Path(cls.tmp.name)
        cls.plugin_dir = cls.tmp_path / "plugins"
        cls.plugin_dir.mkdir()
        # 避免测试期间弹出系统对话框阻塞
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

    # ------------------------------------------------------------------ helpers
    def pump(self, timeout: float = 20.0, condition=None):
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.root.update()
            if condition is not None and condition():
                break
            if condition is None and not self.app.busy:
                # 额外刷新若干轮以处理队列中的回调
                time.sleep(0.02)
                self.root.update()
                if not self.app.busy:
                    return
            time.sleep(0.02)
        self.root.update()

    # ------------------------------------------------------------------ tests
    def test_01_builtin_tabs_and_theme(self):
        expected = {"generate", "extract", "blind", "attack", "recovery", "batch", "api", "capacity",
                    "plugins", "console", "about"}
        self.assertTrue(expected.issubset(set(self.app.tab_instances.keys())))
        for key in expected:
            self.app._select_tab(key)
            self.root.update()
        self.app.toggle_theme()
        self.assertEqual(self.app.theme.name, "dark")
        self.app.toggle_theme()
        self.assertEqual(self.app.theme.name, "light")

    def test_02_generate_and_extract_roundtrip(self):
        app = self.app
        app._select_tab("generate")
        self.root.update()
        gen = app.tab_widgets["generate"]
        out_path = self.tmp_path / "gui_roundtrip.png"
        gen.output_picker.set(str(out_path))
        gen.payload_text.delete("1.0", "end")
        gen.payload_text.insert("1.0", "GUISmokePayload")
        gen.width_var.set("600")
        gen.height_var.set("600")
        gen._run_generate()
        self.pump(condition=lambda: not app.busy and out_path.exists())
        self.assertTrue(out_path.exists())
        self.assertIn("GUISmokePayload", gen.payload_text.get("1.0", "end"))

        app._select_tab("extract")
        self.root.update()
        ext = app.tab_widgets["extract"]
        ext.image_picker.set(str(out_path))
        ext._run_extract()
        self.pump(condition=lambda: not app.busy)
        self.assertEqual(ext.result_text.get("1.0", "end-1c").strip(), "GUISmokePayload")

    def test_03_blind_and_free_watermark(self):
        app = self.app
        app._select_tab("blind")
        self.root.update()
        bl = app.tab_widgets["blind"]
        fixed_path = self.tmp_path / "fixed.png"
        bl.fixed_output.set(str(fixed_path))
        bl._run_fixed_generate()
        self.pump(condition=lambda: not app.busy and fixed_path.exists())
        self.assertTrue(fixed_path.exists())
        bl._run_fixed_extract()
        self.pump(condition=lambda: not app.busy)
        self.assertEqual(bl.fixed_result.get("1.0", "end-1c").strip(), "QcoreScanKit-固定帧盲水印")

        free_path = self.tmp_path / "free.png"
        bl.free_output.set(str(free_path))
        bl._run_free_generate()
        self.pump(condition=lambda: not app.busy and free_path.exists())
        bl._run_free_extract()
        self.pump(condition=lambda: not app.busy)
        self.assertEqual(bl.free_result.get("1.0", "end-1c").strip(), "QcoreScanKit-FreeWatermark")

    def test_04_capacity_and_console(self):
        app = self.app
        app._select_tab("capacity")
        self.root.update()
        cap = app.tab_widgets["capacity"]
        cap._set_size(1200, 1200)
        self.assertIn("2421", cap.capacity_text.get("1.0", "end"))
        cap._fill_sample()
        cap.use_capacity.set(False)
        cap.capacity_bytes_var.set("120")
        cap._fit_metadata()
        result = cap.result_text.get("1.0", "end-1c")
        self.assertLessEqual(len(result.encode("utf-8")), 120)

        app._select_tab("console")
        self.root.update()
        con = app.tab_widgets["console"]
        con.code.delete("1.0", "end")
        con.code.insert("1.0", "value = 6 * 7\nprint('answer', value)\nresult = value\n")
        con._run_code()
        self.pump(condition=lambda: not app.busy)
        output = con.output.get("1.0", "end")
        self.assertIn("answer 42", output)
        self.assertEqual(con.namespace.get("value"), 42)

    def test_05_plugin_registration_reload_and_tool(self):
        from qcore_watermark.gui.plugins import EXAMPLE_PLUGIN_SOURCE
        app = self.app
        plugin_file = self.plugin_dir / "smoke_plugin.py"
        plugin_file.write_text(EXAMPLE_PLUGIN_SOURCE, encoding="utf-8")
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.root.update()
        plugin_keys = [k for k in app.tab_instances if k.startswith("plugin:")]
        self.assertTrue(plugin_keys, "插件页签未注册")
        self.assertTrue(any(t.name == "查看当前图片信息" for t in app.plugins.tools))
        # 执行插件工具（后台任务）
        app._select_tab("plugins")
        self.root.update()
        pt = app.tab_widgets["plugins"]
        index = next(i for i, t in enumerate(app.plugins.tools) if t.name == "查看当前图片信息")
        pt.tool_tree.selection_set(str(index))
        pt._run_selected()
        self.pump(condition=lambda: not app.busy)
        self.assertIn("当前", pt.result_text.get("1.0", "end-1c"))
        # 重新加载后移除插件，页签应消失
        plugin_file.unlink()
        app.plugins.load_all()
        app.refresh_plugins_ui()
        self.root.update()
        self.assertFalse([k for k in app.tab_instances if k.startswith("plugin:")])

    def test_06_batch_directory_recursion_and_output_layout(self):
        app = self.app
        app._select_tab("batch")
        self.root.update()
        bat = app.tab_widgets["batch"]
        bat._clear_files()
        root = self.tmp_path / "batch_root"
        (root / "sub1" / "deep").mkdir(parents=True, exist_ok=True)
        (root / ".hidden").mkdir(exist_ok=True)
        files = [
            (root / "a.png", (240, 180)),
            (root / "sub1" / "b.jpg", (320, 240)),
            (root / "sub1" / "deep" / "c.png", (280, 200)),
        ]
        from PIL import Image
        for f, size in files:
            Image.new("RGB", size, (120, 160, 200)).save(f)
        (root / ".hidden").mkdir(exist_ok=True)
        (root / ".hidden" / "ignored.png").write_bytes(b"placeholder")
        (root / "sub1" / "note.txt").write_text("not an image", encoding="utf-8")
        added = bat._add_directory_recursive(str(root))
        self.assertEqual(added, 3)
        self.assertEqual(len(bat._files), 3)
        rels = sorted(bat._rel_paths.values())
        self.assertEqual(rels, ["batch_root/a.png", "batch_root/sub1/b.jpg",
                                "batch_root/sub1/deep/c.png"])
        tree_vals = [bat.file_tree.item(i, "values") for i in bat.file_tree.get_children()]
        self.assertEqual(len(tree_vals), 3)
        self.assertEqual(sorted(v[2] for v in tree_vals), rels)
        # 重复添加同一目录应全部去重
        self.assertEqual(bat._add_directory_recursive(str(root)), 0)
        self.assertEqual(len(bat._files), 3)

        out = self.tmp_path / "batch_out"
        bat.operation.current(1)
        bat._sync_operation()
        bat.output_dir.set(str(out))
        bat.overwrite.set(True)
        bat.gen_w.set("600")
        bat.gen_h.set("600")
        bat.generate_mode.current(0)
        bat._on_generate_mode_changed()
        bat.payload_template.set("Batch-{name}-{index}")
        bat._start()
        self.pump(timeout=40, condition=lambda: not app.busy and len(bat._results) >= 3)
        self.assertTrue((out / "batch_root" / "a_watermarked.png").exists())
        self.assertTrue((out / "batch_root" / "sub1" / "b_watermarked.png").exists())
        self.assertTrue((out / "batch_root" / "sub1" / "deep" / "c_watermarked.png").exists())
        # 默认嵌入模式应保留每张原图的内容尺寸，而不是生成空白载体
        with Image.open(out / "batch_root" / "a_watermarked.png") as im:
            self.assertEqual(im.size, (240, 180))
        with Image.open(out / "batch_root" / "sub1" / "b_watermarked.png") as im:
            self.assertEqual(im.size, (320, 240))
        with Image.open(out / "batch_root" / "sub1" / "deep" / "c_watermarked.png") as im:
            self.assertEqual(im.size, (280, 200))
        self.assertIn("relative", bat._results[0])
        self.assertEqual(bat._results[0]["relative"], "batch_root/a.png")
        self.assertEqual(bat._results[0]["status"], "成功")

    def test_07_batch_preview_copy_export_and_carrier_mode(self):
        from PIL import Image
        app = self.app
        app._select_tab("batch")
        self.root.update()
        bat = app.tab_widgets["batch"]
        bat._clear_files()
        src = self.tmp_path / "embed_src.png"
        Image.new("RGB", (360, 240), (90, 140, 190)).save(src)
        bat._add_paths([str(src)])
        self.assertEqual(len(bat._files), 1)
        out = self.tmp_path / "embed_out"
        bat.operation.current(1)
        bat._sync_operation()
        bat.generate_mode.current(0)
        bat._on_generate_mode_changed()
        self.assertEqual(str(bat.gen_w_entry.cget("state")), "disabled")
        bat.output_dir.set(str(out))
        bat.overwrite.set(True)
        bat.payload_template.set("Embed-{name}")
        bat._start()
        self.pump(timeout=40, condition=lambda: not app.busy and len(bat._results) >= 1)
        generated = out / "embed_src_watermarked.png"
        self.assertTrue(generated.exists())
        with Image.open(generated) as im:
            self.assertEqual(im.size, (360, 240))
        # 选中结果后应展示对应图片预览与可复制详情
        item = bat.result_tree.get_children()[0]
        bat.result_tree.selection_set(item)
        bat._on_result_select()
        self.root.update()
        self.assertIsNotNone(bat.result_preview.image)
        self.assertIn("Embed-embed_src", bat.result_detail_text.get("1.0", "end"))
        self.assertEqual(str(bat.copy_result_btn.cget("state")), "normal")
        self.assertEqual(str(bat.open_result_btn.cget("state")), "normal")
        # 导出后应显示导出路径并启用打开文件/目录按钮
        export_path = self.tmp_path / "batch_export.json"
        bat._export_to_path(str(export_path), "json", reveal=False)
        self.assertTrue(export_path.exists())
        self.assertIn("batch_export.json", bat.export_path_var.get())
        self.assertEqual(str(bat.open_export_btn.cget("state")), "normal")
        self.assertEqual(str(bat.reveal_export_btn.cget("state")), "normal")
        # 生成的图片可由批量提取重新识别
        bat._clear_files()
        bat._add_paths([str(generated)])
        self.assertEqual(len(bat._files), 1)
        bat.operation.current(0)
        bat._sync_operation()
        bat._start()
        self.pump(timeout=40, condition=lambda: not app.busy and len(bat._results) >= 1)
        self.assertEqual(bat._results[0]["status"], "成功")
        self.assertEqual(bat._results[0]["text"], "Embed-embed_src")
        # 新建载体图模式仍可按指定尺寸生成
        bat._clear_files()
        bat._add_paths([str(src)])
        out2 = self.tmp_path / "carrier_out"
        bat.operation.current(1)
        bat._sync_operation()
        bat.generate_mode.current(1)
        bat._on_generate_mode_changed()
        self.assertEqual(str(bat.gen_w_entry.cget("state")), "normal")
        bat.output_dir.set(str(out2))
        bat.gen_w.set("320")
        bat.gen_h.set("240")
        bat._start()
        self.pump(timeout=40, condition=lambda: not app.busy and len(bat._results) >= 1)
        carrier = next(out2.rglob("*.png"))
        with Image.open(carrier) as im:
            self.assertEqual(im.size, (320, 240))
        self.assertEqual(app.config.get("batch", {}).get("generate_mode"), 1)

    def test_08_drag_drop_files_and_directories(self):
        from PIL import Image
        from qcore_watermark.gui.common import parse_drop_paths
        app = self.app
        try:
            import tkinterdnd2  # noqa: F401
            has_dnd = True
        except Exception:  # noqa: BLE001
            has_dnd = False
        if has_dnd:
            self.assertTrue(app._drag_drop_enabled)
        root = self.tmp_path / "drop_root"
        sub = root / "sub dir"
        sub.mkdir(parents=True, exist_ok=True)
        img1 = root / "a one.png"
        img2 = sub / "b two.png"
        img3 = root / "sub dir" / "ignored.txt"
        Image.new("RGB", (320, 240), (100, 130, 160)).save(img1)
        Image.new("RGB", (360, 260), (130, 100, 160)).save(img2)
        img3.write_text("not image", encoding="utf-8")
        # 含空格的路径与花括号列表解析
        self.assertEqual(parse_drop_paths(None, "{" + str(img1) + "}"), [str(img1)])
        parsed = parse_drop_paths(None, "{" + str(img1) + "} {" + str(img2) + "}")
        self.assertEqual(parsed, [str(img1), str(img2)])
        self.assertEqual(parse_drop_paths(None, img1.as_uri()), [str(img1)])
        # 批量页直接拖入图片+目录：目录递归子目录，跳过非图片，重复拖入去重
        app._select_tab("batch")
        self.root.update()
        bat = app.tab_widgets["batch"]
        bat._clear_files()
        self.assertTrue(app._on_drop_paths([str(img1), str(root)]))
        self.root.update()
        self.assertEqual(len(bat._files), 2)
        self.assertEqual(sorted(bat._rel_paths.values()), [
            "a one.png", "drop_root/sub dir/b two.png",
        ])
        self.assertFalse(app._on_drop_paths([str(root)]))
        self.assertEqual(len(bat._files), 2)
        # 在非批量页拖入目录：自动切到批量处理并递归导入
        bat._clear_files()
        gen = app.tab_widgets["generate"]
        app._select_tab("generate")
        self.root.update()
        self.assertTrue(app._on_drop_paths([str(root)]))
        self.root.update()
        self.assertEqual(app.current_key, "batch")
        self.assertEqual(len(bat._files), 2)
        # 在生成页拖入图片：切换为已有图片载体并预览
        app._select_tab("generate")
        self.root.update()
        self.assertTrue(app._on_drop_paths([str(img1)]))
        self.root.update()
        self.assertEqual(gen.source_mode.get(), "custom")
        self.assertEqual(gen.carrier_picker.get(), str(img1.resolve()))
        self.assertIsNotNone(gen.preview.image)
        # 提取 / 攻击 / 恢复页拖入图片：填入输入并加载预览
        for key in ("extract", "attack", "recovery"):
            app._select_tab(key)
            self.root.update()
            tab = app.tab_widgets[key]
            self.assertTrue(app._on_drop_paths([str(img2)]))
            self.root.update()
            self.assertEqual(tab.image_picker.get(), str(img2.resolve()))
            self.assertIsNotNone(tab.preview.image)
        # 盲水印固定帧/自由水印页拖入图片：设为已有图片载体并预览
        app._select_tab("blind")
        self.root.update()
        blind_tab = app.tab_widgets["blind"]
        blind_tab.notebook.select(0)
        self.assertTrue(app._on_drop_paths([str(img1)]))
        self.root.update()
        self.assertEqual(blind_tab.fixed_source.get(), "custom")
        self.assertEqual(blind_tab.fixed_carrier.get(), str(img1.resolve()))
        blind_tab.notebook.select(1)
        self.assertTrue(app._on_drop_paths([str(img2)]))
        self.root.update()
        self.assertEqual(blind_tab.free_source.get(), "custom")
        self.assertEqual(blind_tab.free_carrier.get(), str(img2.resolve()))
        # 不支持拖入的页面给出提示而不是静默失败
        app._select_tab("capacity")
        self.root.update()
        self.assertFalse(app._on_drop_paths([str(img1)]))
        self.assertIn("不支持拖入图片", app._toast_label.cget("text"))
        # 拖入悬停状态进入/离开恢复
        app._select_tab("batch")
        self.root.update()
        app._drop_enter()
        self.assertEqual(str(self.root.cget("cursor")), "plus")
        self.assertIn("松开鼠标", app.status_var.get())
        app._drop_leave()
        deadline = time.time() + 1.0
        while time.time() < deadline and app.status_var.get() != "就绪":
            self.root.update()
            time.sleep(0.02)
        self.assertEqual(app.status_var.get(), "就绪")

    def test_09_layout_stability_across_pages(self):
        from tkinter import ttk
        from PIL import Image
        from qcore_watermark.gui.common import ScrollableFrame
        app = self.app
        img = self.tmp_path / "stable.png"
        Image.new("RGB", (900, 600), (110, 140, 170)).save(img)
        report = (
            "攻击类型：裁剪\n参数：x=0.1, y=0.1, w=0.8, h=0.8, scale=1.0\n"
            "输出文件：/Users/demo/very/long/path/where/output/attack_result.png\n"
            "输出尺寸：900 × 600\n水印验证：成功 文本='StablePayload'\n"
            "algorithm=0 extended=False confidence=0.9123 block_count=64\n耗时：0.12 秒"
        )
        for key in ("generate", "extract", "attack", "recovery"):
            app._select_tab(key)
            self.root.update()
            tab = app.tab_widgets[key]
            scroll = tab.winfo_children()[0]
            preview = tab.preview
            result = tab.result_panel
            picker = getattr(tab, "image_picker", None) or getattr(tab, "carrier_picker", None)
            width0 = scroll.canvas.winfo_width()
            inner0 = scroll.inner.winfo_reqheight()
            prev0 = preview.winfo_reqheight()
            res0 = result.winfo_reqheight()
            preview.set_image(img)
            self.root.update()
            self.assertEqual(preview.winfo_reqheight(), prev0, key)
            self.assertEqual(scroll.inner.winfo_reqheight(), inner0, key)
            self.assertEqual(scroll.canvas.winfo_width(), width0, key)
            result.show_text_report(report, status="success", title="完成")
            self.root.update()
            self.assertEqual(result.winfo_reqheight(), res0, key)
            self.assertEqual(scroll.inner.winfo_reqheight(), inner0, key)
            self.assertEqual(scroll.canvas.winfo_width(), width0, key)
            preview.clear()
            self.root.update()
            self.assertEqual(preview.winfo_reqheight(), prev0, key)
            self.assertEqual(scroll.inner.winfo_reqheight(), inner0, key)
            self.assertEqual(scroll.canvas.winfo_width(), width0, key)
            picker.set_error("图片不存在，请检查路径")
            self.root.update()
            self.assertEqual(scroll.inner.winfo_reqheight(), inner0, key)
            self.assertEqual(scroll.canvas.winfo_width(), width0, key)
            picker.clear_error()
            self.root.update()
            self.assertEqual(scroll.inner.winfo_reqheight(), inner0, key)
            self.assertEqual(scroll.canvas.winfo_width(), width0, key)
        # 攻击类型切换
        app._select_tab("attack")
        self.root.update()
        atk = app.tab_widgets["attack"]
        atk_scroll = atk.winfo_children()[0]
        atk_w, atk_h = atk_scroll.canvas.winfo_width(), atk_scroll.inner.winfo_reqheight()
        for idx in range(len(atk.attack_choice.cget("values"))):
            atk.attack_choice.current(idx)
            atk._show_params()
            self.root.update()
            self.assertEqual(atk_scroll.canvas.winfo_width(), atk_w)
            self.assertEqual(atk_scroll.inner.winfo_reqheight(), atk_h)
        # 恢复模式切换
        app._select_tab("recovery")
        self.root.update()
        rec = app.tab_widgets["recovery"]
        rec_scroll = rec.winfo_children()[0]
        rec_w, rec_h = rec_scroll.canvas.winfo_width(), rec_scroll.inner.winfo_reqheight()
        for idx in range(len(rec.mode_choice.cget("values"))):
            rec.mode_choice.current(idx)
            rec._show_mode()
            self.root.update()
            self.assertEqual(rec_scroll.canvas.winfo_width(), rec_w)
            self.assertEqual(rec_scroll.inner.winfo_reqheight(), rec_h)
        # 自由水印输入模式切换
        app._select_tab("blind")
        self.root.update()
        blind_tab = app.tab_widgets["blind"]
        blind_tab.notebook.select(1)
        self.root.update()
        bl_scroll = blind_tab.winfo_children()[0]
        bl_w, bl_h = bl_scroll.canvas.winfo_width(), bl_scroll.inner.winfo_reqheight()
        for mode in ("raw", "bits", "image"):
            blind_tab.free_mode.set(mode)
            blind_tab._switch_free_mode()
            self.root.update()
            self.assertEqual(bl_scroll.canvas.winfo_width(), bl_w)
            self.assertEqual(bl_scroll.inner.winfo_reqheight(), bl_h)
        # 滚动条出现/隐藏时内容宽度保持不变（固定槽位）
        holder = ttk.Frame(self.root)
        holder.place(x=0, y=0, width=360, height=260)
        scroll = ScrollableFrame(holder, app.theme, padding=0)
        scroll.pack(fill="both", expand=True)
        self.root.update()
        width_before = scroll.canvas.winfo_width()
        self.assertFalse(scroll._vbar_visible)
        labels = []
        for i in range(30):
            lbl = ttk.Label(scroll.inner, text=f"row {i}")
            lbl.pack()
            labels.append(lbl)
        self.root.update()
        self.assertTrue(scroll._vbar_visible)
        self.assertEqual(scroll.canvas.winfo_width(), width_before)
        # 隐藏滚动条时固定槽位仍保留，内容宽度不变
        scroll.vbar.pack_forget()
        scroll._vbar_visible = False
        self.root.update()
        self.assertEqual(scroll.canvas.winfo_width(), width_before)
        # 确保内部控件滚动到视口内：首次真实滚动，第二次已可见不重复滚动
        moved = scroll.ensure_visible(labels[-1], margin=10)
        self.root.update()
        self.assertTrue(moved)
        view_h = scroll.canvas.winfo_height()
        top_px = float(scroll.canvas.canvasy(0))
        label_top = labels[-1].winfo_rooty() - scroll.inner.winfo_rooty()
        label_bottom = label_top + labels[-1].winfo_height()
        self.assertGreaterEqual(label_top, top_px - 1)
        self.assertLessEqual(label_bottom, top_px + view_h + 1)
        self.assertFalse(scroll.ensure_visible(labels[-1], margin=10))
        holder.destroy()



if __name__ == "__main__":
    unittest.main()