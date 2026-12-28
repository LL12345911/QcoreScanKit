"""接口批量提取水印测试：字段路径、分页、URL 分割、下载与提取。"""

from __future__ import annotations

import io
import json
import tempfile
import threading
import time
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from PIL import Image

from qcore_watermark import api_batch, watermark

try:
    import tkinter as tk
    TK_AVAILABLE = True
except Exception:  # noqa: BLE001
    tk = None  # type: ignore[assignment]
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


def _png_bytes(image: Image.Image) -> bytes:
    buf = io.BytesIO()
    image.save(buf, format="PNG")
    return buf.getvalue()


class _Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):  # 静默测试日志
        return

    def _send_json(self, obj, status: int = 200):
        data = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _send_image(self, name: str):
        data = self.server.images.get(name)  # type: ignore[attr-defined]
        if data is None:
            self.send_error(404, "image not found")
            return
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(parsed.query, keep_blank_values=True))
        if parsed.path.startswith("/img/"):
            self._send_image(parsed.path.rsplit("/", 1)[-1])
            return
        if parsed.path == "/api/template":
            page = int(query.get("page", "1"))
            size = int(query.get("page_size", "20"))
            self.server.request_log.append(("GET", parsed.path, page, size, None))  # type: ignore[attr-defined]
            if page == 1:
                self._send_json({
                    "code": 0,
                    "TotalAccount": 3,
                    "data": {
                        "totalPages": 2,
                        "list": [
                            {"id": 1, "images": "/img/good1.png|/img/good2.png"},
                            {"id": 2, "images": "/img/good2.png"},
                        ],
                    },
                })
            elif page == 2:
                self._send_json({
                    "code": 0,
                    "TotalAccount": 3,
                    "data": {
                        "totalPages": 2,
                        "list": [{"id": 3, "images": "/img/good3.png"}],
                    },
                })
            else:
                self._send_json({"code": 0, "TotalAccount": 3,
                                 "data": {"totalPages": 2, "list": []}})
            return
        if parsed.path == "/api/query":
            page = int(query.get("pageNum", "1"))
            size = int(query.get("pageSize", "20"))
            self.server.request_log.append(("GET", parsed.path, page, size, None))  # type: ignore[attr-defined]
            pages = {
                1: [{"url": "/img/good1.png"}, {"url": "/img/good2.png, /img/good2.png"}],
                2: [{"url": "/img/good3.png"}],
            }
            self._send_json({"data": {"records": pages.get(page, [])}})
            return
        if parsed.path == "/api/hasmore":
            page = int(query.get("page", "1"))
            self.server.request_log.append(("GET", parsed.path, page, 0, None))  # type: ignore[attr-defined]
            if page == 1:
                self._send_json({"data": {"items": [{"pic": "/img/good1.png"}], "hasMore": True}})
            elif page == 2:
                self._send_json({"data": {"items": [{"pic": "/img/good2.png"}], "hasMore": False}})
            else:
                self._send_json({"data": {"items": [], "hasMore": False}})
            return
        if parsed.path == "/api/repeated":
            page = int(query.get("page", "1"))
            self.server.request_log.append(("GET", parsed.path, page, 0, None))  # type: ignore[attr-defined]
            self._send_json({"data": {"list": [{"url": "/img/good1.png"}]}})
            return
        if parsed.path == "/api/badjson":
            body = b"<html>not json</html>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self._send_json({"error": "not found"}, status=404)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length else b"{}"
        body = json.loads(raw.decode("utf-8"))
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path == "/api/post":
            page = int(body.get("page", 1))
            size = int(body.get("size", 0))
            self.server.request_log.append(("POST", parsed.path, page, size, body))  # type: ignore[attr-defined]
            if page == 1:
                self._send_json({"data": {"list": [{"images": ["/img/good1.png", "/img/good2.png"]}], "hasMore": True}})
            else:
                self._send_json({"data": {"list": [{"images": "/img/good3.png"}], "hasMore": False}})
            return
        self._send_json({"error": "not found"}, status=404)


class ApiBatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        images = {
            "good1.png": _png_bytes(watermark.create_carrier_image("API-水印-1", 300, 300)),
            "good2.png": _png_bytes(watermark.create_carrier_image("API-水印-2", 300, 300)),
            "good3.png": _png_bytes(watermark.create_carrier_image("API-水印-3", 300, 300)),
            "plain.png": _png_bytes(Image.new("RGB", (300, 300), (200, 200, 200))),
        }
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        cls.server.images = images  # type: ignore[attr-defined]
        cls.server.request_log = []  # type: ignore[attr-defined]
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        self.server.request_log.clear()

    def base(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def test_01_field_path_and_split_helpers(self):
        data = {"data": {"list": [{"images": "a.png|b.png"}], "pageInfo": {"total": 3}, "image-url": "x"}}
        self.assertEqual(api_batch.get_by_path(data, "data.pageInfo.total"), 3)
        self.assertEqual(api_batch.get_by_path(data, 'data["image-url"]'), "x")
        self.assertEqual(api_batch.get_by_path(data, "data['pageInfo'].total"), 3)
        self.assertEqual(api_batch.get_by_path(data, "$.data.pageInfo.total"), 3)
        self.assertEqual(api_batch.get_by_path(data, ""), data)
        self.assertEqual(api_batch.get_by_path(data, "data.list[0].images"), "a.png|b.png")
        with self.assertRaises(api_batch.ApiFieldPathError):
            api_batch.get_by_path(data, "data.missing")
        with self.assertRaises(api_batch.ApiFieldPathError):
            api_batch.get_by_path(data, "data.list[3].images")

        self.assertEqual(api_batch.split_url_values("a,b,, c ", ","), ["a", "b", "c"])
        self.assertEqual(api_batch.split_url_values("a\nb\tc", "\\s"), ["a", "b", "c"])
        self.assertEqual(api_batch.split_url_values("a|b", "|"), ["a", "b"])
        self.assertEqual(api_batch.split_url_values(["a", "b,c"], ","), ["a", "b", "c"])
        self.assertEqual(api_batch.split_url_values("  one  ", ""), ["one"])

        urls, items = api_batch.extract_page_urls(
            {"data": {"list": [
                {"images": "https://cdn.example.com/1.png|/rel/2.png"},
                {"images": "ftp://ignored, javascript:alert(1)"},
                {"noField": "x"},
            ]}},
            "data.list", "images", "|", "https://api.example.com/v1/list?page=1",
        )
        self.assertEqual(items, 3)
        self.assertEqual(urls, ["https://cdn.example.com/1.png", "https://api.example.com/rel/2.png"])
        urls2, _ = api_batch.extract_page_urls({"data": {"urls": ["/img/a.png", "/img/b.png"]}}, "data.urls", "", ",", "http://h/x")
        self.assertEqual(urls2, ["http://h/img/a.png", "http://h/img/b.png"])
        with self.assertRaises(api_batch.ApiBatchError):
            api_batch.extract_page_urls({"data": {"list": [{"images": "/img/a.png"}]}}, "data.list", "", ",", "http://h")

    def test_02_template_pagination_and_extract(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/template?page={page}&page_size={page_size}"),
            data_path="data.list",
            url_field="images",
            separator="|",
            pagination_mode="template",
            start_page=1,
            page_size=2,
            total_pages_path="data.totalPages",
            workers=2,
            timeout=10,
        )
        logs = []
        progress = []
        cfg_result = api_batch.run_api_batch(
            cfg, log=logs.append, progress=lambda f, t: progress.append((f, t)),
        )
        self.assertEqual(cfg_result["fetch"]["pages_fetched"], 2)
        self.assertEqual(cfg_result["fetch"]["stop_reason"], "total_pages")
        self.assertEqual(cfg_result["urls"], [
            self.base("/img/good1.png"), self.base("/img/good2.png"), self.base("/img/good3.png"),
        ])
        self.assertEqual(cfg_result["summary"]["total"], 3)
        self.assertEqual(cfg_result["summary"]["success"], 3)
        self.assertEqual(cfg_result["summary"]["failed"], 0)
        texts = {r["url"]: r["text"] for r in cfg_result["results"]}
        self.assertEqual(texts[self.base("/img/good1.png")], "API-水印-1")
        self.assertEqual(texts[self.base("/img/good2.png")], "API-水印-2")
        self.assertEqual(texts[self.base("/img/good3.png")], "API-水印-3")
        self.assertTrue(all(r["status"] == "成功" for r in cfg_result["results"]))
        self.assertEqual([r["index"] for r in cfg_result["results"]], [1, 2, 3])
        self.assertTrue(any("请求第 1 页" in line for line in logs))
        self.assertTrue(progress)
        # 第 2 页重复的 good1 应被全局去重
        self.assertEqual([entry[2] for entry in self.server.request_log], [1, 2])

    def test_03_query_param_pagination_until_empty_and_dedupe(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/query"),
            data_path="data.records",
            url_field="url",
            separator=",",
            pagination_mode="query",
            page_param="pageNum",
            page_size_param="pageSize",
            page_size=2,
            workers=3,
            timeout=10,
        )
        res = api_batch.run_api_batch(cfg)
        self.assertEqual(res["fetch"]["pages_fetched"], 3)
        self.assertEqual(res["fetch"]["stop_reason"], "empty")
        self.assertEqual(res["fetch"]["pagination_mode"], "query")
        self.assertEqual(res["urls"], [
            self.base("/img/good1.png"), self.base("/img/good2.png"), self.base("/img/good3.png"),
        ])
        self.assertEqual(res["summary"]["success"], 3)
        self.assertEqual([entry[2] for entry in self.server.request_log], [1, 2, 3])
        self.assertEqual(self.server.request_log[0][3], 2)

    def test_04_post_body_and_has_more(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/post"),
            method="POST",
            body_template='{"page": {page}, "size": {page_size}}',
            headers="X-Token: abc\nContent-Type: application/json",
            data_path="data.list",
            url_field="images",
            pagination_mode="template",
            start_page=1,
            page_size=5,
            has_more_path="data.hasMore",
            workers=2,
            timeout=10,
        )
        res = api_batch.run_api_batch(cfg)
        self.assertEqual(res["fetch"]["pages_fetched"], 2)
        self.assertEqual(res["fetch"]["stop_reason"], "has_more")
        self.assertEqual(len(res["urls"]), 3)
        self.assertEqual(res["summary"]["success"], 3)
        self.assertEqual([entry[0] for entry in self.server.request_log], ["POST", "POST"])
        self.assertEqual(self.server.request_log[0][4], {"page": 1, "size": 5})
        self.assertEqual(self.server.request_log[1][4], {"page": 2, "size": 5})

    def test_05_repeated_page_stops_without_duplicate_urls(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/repeated"),
            data_path="data.list",
            url_field="url",
            pagination_mode="auto",
            page_size=10,
            timeout=10,
        )
        res = api_batch.run_api_batch(cfg)
        self.assertEqual(res["fetch"]["pages_fetched"], 2)
        self.assertEqual(res["fetch"]["stop_reason"], "repeated")
        self.assertEqual(res["urls"], [self.base("/img/good1.png")])
        self.assertEqual(len(self.server.request_log), 2)

    def test_06_preview_errors_and_cancel(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/template?page={page}&page_size={page_size}"),
            data_path="data.list",
            url_field="images",
            separator="|",
            pagination_mode="template",
        )
        preview = api_batch.preview_first_page(cfg)
        self.assertEqual(preview["page"], 1)
        self.assertEqual(preview["item_count"], 2)
        self.assertEqual(preview["urls"], [self.base("/img/good1.png"), self.base("/img/good2.png")])
        self.assertEqual(preview["raw_url_count"], 3)

        with self.assertRaises(api_batch.ApiBatchError) as ctx:
            api_batch.preview_first_page(api_batch.ApiBatchConfig(
                url_template=self.base("/api/template?page={page}"),
                data_path="data.missing", url_field="images",
            ))
        self.assertIn("data.missing", str(ctx.exception))

        with self.assertRaises(api_batch.ApiBatchError) as ctx:
            api_batch.preview_first_page(api_batch.ApiBatchConfig(
                url_template=self.base("/api/badjson"),
                data_path="data.list", url_field="images",
            ))
        self.assertIn("不是合法 JSON", str(ctx.exception))

        with self.assertRaises(api_batch.ApiBatchError):
            api_batch.ApiBatchConfig(url_template=self.base("/api/template"), headers="BadHeaderLine").normalized()

        cancel = threading.Event()
        cancel.set()
        res = api_batch.fetch_all_image_urls(api_batch.ApiBatchConfig(
            url_template=self.base("/api/template?page={page}"), data_path="data.list", url_field="images",
        ), cancel_event=cancel)
        self.assertTrue(res["cancelled"])
        self.assertEqual(res["urls"], [])

    def test_07_failed_items_reported(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/hasmore"),
            data_path="data.items",
            url_field="pic",
            pagination_mode="auto",
            has_more_path="data.hasMore",
            workers=2,
            timeout=10,
        )
        res = api_batch.run_api_batch(cfg)
        self.assertEqual(res["summary"]["success"], 2)
        self.assertEqual(res["summary"]["failed"], 0)

        fail_cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/template?page={page}&page_size={page_size}"),
            data_path="data.list", url_field="images", separator="|",
            pagination_mode="none", workers=1, timeout=10,
        )
        # 直接验证单张下载失败与无水印的返回
        rec404 = api_batch._process_one(1, self.base("/img/not-exist.png"), fail_cfg, {}, None)
        self.assertEqual(rec404["status"], "失败")
        self.assertIn("404", rec404["error"])
        rec_plain = api_batch._process_one(2, self.base("/img/plain.png"), fail_cfg, {}, None)
        self.assertEqual(rec_plain["status"], "失败")
        self.assertEqual(rec_plain["text"], "")
        self.assertTrue(rec_plain["error"])

    def test_09_url_space_and_control_char_encoding(self):
        raw_url = (
            "https://api.caroltech.cn/Api/ApiForApp/GetAssListByWhereNew?"
            "A_IsBridegQues=&A_OrderCode=&C_Code=021QPGLS&Cu_CompanyId=17&Cu_Userid=18"
            "&Etime=2026-12-31 23:59:59&IsPg=&PageIndex={page}&PageSize={page_size}"
            "&QuesType=0&RoadId=0&Source=0&StatusType=9&Stime=2026-12-01 00:00:00"
            "&YHCompanyId=0&gdly=0&isadmin=1&remark=&zhen="
        )
        cfg = api_batch.ApiBatchConfig(
            url_template=raw_url,
            data_path="data.list",
            url_field="images",
            pagination_mode="auto",
            page_size=20,
        ).normalized()
        self.assertEqual(cfg.pagination_mode, "auto")
        request_url, _ = api_batch._build_request_for_page(cfg, 1)
        self.assertNotIn(" ", request_url)
        parsed = urllib.parse.urlsplit(request_url)
        self.assertEqual(parsed.scheme, "https")
        self.assertEqual(parsed.netloc, "api.caroltech.cn")
        query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        self.assertEqual(query["Etime"], ["2026-12-31 23:59:59"])
        self.assertEqual(query["Stime"], ["2026-12-01 00:00:00"])
        self.assertEqual(query["PageIndex"], ["1"])
        self.assertEqual(query["PageSize"], ["20"])
        self.assertEqual(query["C_Code"], ["021QPGLS"])
        self.assertEqual(query["A_IsBridegQues"], [""])
        self.assertIn("Etime=2026-12-31%2023%3A59%3A59", request_url)
        # 带空格的相对图片地址也会被正确编码
        self.assertEqual(
            api_batch.normalize_image_url("/images/电池 图 1.png", "https://cdn.example.com/api/list"),
            "https://cdn.example.com/images/%E7%94%B5%E6%B1%A0%20%E5%9B%BE%201.png",
        )
        self.assertEqual(
            api_batch.sanitize_url("https://example.com/a b/中文?q=x y&k=1"),
            "https://example.com/a%20b/%E4%B8%AD%E6%96%87?q=x%20y&k=1",
        )

    def test_11_gui_result_selection_layout_is_stable(self):
        """选中不同结果时，列表宽度、详情宽度、结果区高度与页面滚动位置不得抖动。"""
        if not _tk_usable():
            self.skipTest("当前环境无法创建 Tk 窗口")
        from qcore_watermark.gui.app import WatermarkApp
        with tempfile.TemporaryDirectory(prefix="qcore_api_gui_layout_") as tmp:
            root = tk.Tk()
            try:
                root.attributes("-alpha", 0.0)
            except tk.TclError:
                pass
            root.geometry("1180x760+20+20")
            try:
                app = WatermarkApp(
                    root, theme_name="light", plugin_dirs=[],
                    default_plugin_dir=str(Path(tmp) / "plugins"),
                    config_path=str(Path(tmp) / "gui_config.json"),
                )
                app._select_tab("api")
                root.update()
                tab = app.tab_widgets["api"]
                scroll = tab.winfo_children()[0]
                records = [
                    {
                        "status": "成功", "text": "短水印", "url": "/img/a.jpg",
                        "algorithm": 1, "algorithm_name": "blind", "confidence": 0.92,
                        "extended": False, "width": 100, "height": 100,
                        "size_bytes": 1000, "elapsed_ms": 12, "index": 1,
                    },
                    {
                        "status": "成功", "text": "长水印文本" * 20,
                        "url": "https://api.example.com/Upload/Images/2026/09/03/" + "a" * 90 + "/image_141018_ID5.jpg",
                        "algorithm": 2, "algorithm_name": "blind_watermark_extended", "confidence": 0.98,
                        "extended": True, "width": 4000, "height": 3000,
                        "size_bytes": 2345678, "elapsed_ms": 1234, "index": 2,
                    },
                ]
                items = []
                for rec in records:
                    rid = tab.tree.insert("", "end", values=(rec["index"], rec["status"], rec["text"], rec["url"], ""))
                    tab._item_records[rid] = rec
                    items.append(rid)
                root.update()
                snapshots = []
                for rid in items:
                    tab.tree.selection_set(rid)
                    tab._on_select()
                    root.update()
                    root.update_idletasks()
                    snapshots.append((
                        tab.tree.winfo_width(), tab.tree.winfo_height(),
                        tab.result_panel.winfo_width(), tab.result_panel.winfo_height(),
                        tab.result_panel.master.winfo_height(),
                        tuple(round(v, 4) for v in scroll.canvas.yview()),
                    ))
                self.assertEqual(snapshots[0], snapshots[1])
                self.assertGreaterEqual(tab.result_panel.winfo_width(), 320)
            finally:
                try:
                    if "app" in locals():
                        app._closing = True
                    root.destroy()
                except Exception:  # noqa: BLE001
                    pass

    def test_12_preview_cache_copy_and_export_visibility(self):
        """下载后应生成预览缓存；选中可看图片与可复制水印；导出后路径与打开按钮可见。"""
        with tempfile.TemporaryDirectory(prefix="qcore_api_preview_") as tmp:
            preview_dir = Path(tmp) / "previews"
            cfg = api_batch.ApiBatchConfig(
                url_template=self.base("/api/template?page={page}&page_size={page_size}"),
                data_path="data.list",
                url_field="images",
                separator="|",
                pagination_mode="auto",
                page_size=2,
                total_count_path="TotalAccount",
                workers=2,
                timeout=10,
            )
            core = api_batch.run_api_batch(cfg, preview_dir=str(preview_dir))
            self.assertEqual(len(core["results"]), 3)
            for rec in core["results"]:
                path = Path(rec.get("preview_path") or "")
                self.assertTrue(path.is_file(), f"预览文件不存在：{path}")
                with Image.open(path) as img:
                    self.assertGreater(img.width, 0)
                    self.assertGreater(img.height, 0)

            if not _tk_usable():
                self.skipTest("当前环境无法创建 Tk 窗口")
            from qcore_watermark.gui.app import WatermarkApp
            root = tk.Tk()
            try:
                root.attributes("-alpha", 0.0)
            except tk.TclError:
                pass
            root.geometry("1180x760+20+20")
            try:
                app = WatermarkApp(
                    root, theme_name="light", plugin_dirs=[],
                    default_plugin_dir=str(Path(tmp) / "plugins"),
                    config_path=str(Path(tmp) / "gui_config.json"),
                )
                app._select_tab("api")
                root.update()
                tab = app.tab_widgets["api"]
                tab.url_var.set(cfg.url_template)
                tab.data_path_var.set("data.list")
                tab.url_field_var.set("images")
                tab.separator_var.set("|")
                tab.total_count_path_var.set("TotalAccount")
                tab.page_size_var.set("2")
                tab.workers_var.set("2")
                tab._run()
                deadline = time.time() + 30
                while time.time() < deadline:
                    root.update()
                    if not app.busy and len(tab._results) >= 3:
                        break
                    time.sleep(0.02)
                root.update()
                self.assertEqual(len(tab._results), 3)
                children = tab.tree.get_children()
                self.assertTrue(children)
                first = children[0]
                tab.tree.selection_set(first)
                tab.tree.focus(first)
                tab._on_select()
                root.update()
                record = tab._item_records[first]
                self.assertTrue(Path(record["preview_path"]).is_file())
                self.assertIsNotNone(tab.result_preview.image)
                self.assertIn("原图 300 × 300 像素", tab.result_preview.info_var.get())
                self.assertTrue(tab.copy_text_btn.instate(["!disabled"]))
                self.assertTrue(tab.copy_url_btn.instate(["!disabled"]))
                tab._copy_selected_text()
                self.assertEqual(root.clipboard_get(), record["text"])

                out_path = Path(tmp) / "导出结果.json"
                returned = tab._export_to_path(str(out_path), "json", reveal=False)
                self.assertEqual(returned, str(out_path.resolve()))
                self.assertTrue(out_path.is_file())
                exported = json.loads(out_path.read_text(encoding="utf-8"))
                self.assertEqual(len(exported["results"]), 3)
                self.assertTrue(all("preview_path" not in r for r in exported["results"]))
                self.assertIn("导出结果.json", tab.export_path_var.get())
                self.assertTrue(tab.open_export_btn.instate(["!disabled"]))
                self.assertTrue(tab.reveal_export_btn.instate(["!disabled"]))
                self.assertEqual(tab._last_export_path, str(out_path.resolve()))
            finally:
                try:
                    if "app" in locals():
                        for widget in list(app.tab_widgets.values()):
                            handler = getattr(widget, "on_close", None)
                            if callable(handler):
                                handler()
                        app._closing = True
                    root.destroy()
                except Exception:  # noqa: BLE001
                    pass

    def test_10_total_count_field_pagination(self):
        cfg = api_batch.ApiBatchConfig(
            url_template=self.base("/api/template?page={page}&page_size={page_size}"),
            data_path="data.list",
            url_field="images",
            separator="|",
            pagination_mode="auto",
            page_size=2,
            total_count_path="TotalAccount",
            workers=2,
            timeout=10,
        )
        res = api_batch.run_api_batch(cfg)
        self.assertEqual(res["fetch"]["pages_fetched"], 2)
        self.assertEqual(res["fetch"]["stop_reason"], "total_count")
        self.assertEqual(len(res["urls"]), 3)
        self.assertEqual(res["summary"]["success"], 3)
        self.assertEqual([entry[2] for entry in self.server.request_log], [1, 2])

    def test_08_gui_tab_integration(self):
        if not _tk_usable():
            self.skipTest("当前环境无法创建 Tk 窗口")
        from qcore_watermark.gui.app import WatermarkApp
        with tempfile.TemporaryDirectory(prefix="qcore_api_gui_") as tmp:
            root = tk.Tk()
            root.withdraw()
            try:
                app = WatermarkApp(
                    root, theme_name="light", plugin_dirs=[],
                    default_plugin_dir=str(Path(tmp) / "plugins"),
                    config_path=str(Path(tmp) / "gui_config.json"),
                )
                root.update()
                self.assertIn("api", app.tab_instances)
                app._select_tab("api")
                root.update()
                tab = app.tab_widgets["api"]
                tab.url_var.set(self.base("/api/template?page={page}&page_size={page_size}"))
                tab.data_path_var.set("data.list")
                tab.url_field_var.set("images")
                tab.separator_var.set("|")
                tab.total_pages_path_var.set("data.totalPages")
                tab.page_size_var.set("2")
                tab.workers_var.set("2")
                tab._run()
                deadline = time.time() + 30
                while time.time() < deadline:
                    root.update()
                    if not app.busy and len(tab._results) >= 3:
                        break
                    time.sleep(0.02)
                root.update()
                self.assertEqual(len(tab._results), 3)
                self.assertEqual(tab._url_total, 3)
                self.assertEqual(tab._last_summary.get("success"), 3)
                self.assertEqual({r["text"] for r in tab._results}, {"API-水印-1", "API-水印-2", "API-水印-3"})
                children = tab.tree.get_children()
                self.assertEqual(len(children), 3)
                tab.tree.selection_set(children[0])
                tab.tree.focus(children[0])
                tab._on_select()
                self.assertIn(tab.result_text.get("1.0", "end-1c").strip(), {"API-水印-1", "API-水印-2", "API-水印-3"})
                # 配置已持久化
                saved = json.loads((Path(tmp) / "gui_config.json").read_text(encoding="utf-8"))
                self.assertEqual(saved["api"]["data_path"], "data.list")
                self.assertEqual(saved["api"]["separator"], "|")
                self.assertEqual(saved["api"]["total_pages_path"], "data.totalPages")
                # 清空结果
                tab._clear_results()
                self.assertEqual(len(tab._results), 0)
                self.assertEqual(tab.tree.get_children(), ())
                # 参数校验错误内联提示
                tab.url_var.set("")
                tab._preview()
                self.assertIn("参数错误", tab.error_var.get())
            finally:
                try:
                    if "app" in locals():
                        for widget in list(app.tab_widgets.values()):
                            handler = getattr(widget, "on_close", None)
                            if callable(handler):
                                handler()
                        app._closing = True
                    root.destroy()
                except Exception:  # noqa: BLE001
                    pass


    def test_13_parse_url_text_handles_brackets_parentheses_and_dedupe(self):
        sample = (
            "【https://fullview.caroltech.cn/RoadDoctor/PatrolImgs/Images/202612281238558610000-"
            "MacCatalyst27.3V1.0(1)-00533A601B-C17(UU18)-WM.jpg\n"
            "https://example.com/a.jpg，https://example.com/b(1).jpg）\n"
            "https://example.com/c.jpg,https://example.com/d.jpg\n"
            "https://example.com/a.jpg\n"
            "ftp://example.com/ignore.jpg"
            "】"
        )
        urls = api_batch.parse_url_text(sample)
        self.assertEqual(urls, [
            "https://fullview.caroltech.cn/RoadDoctor/PatrolImgs/Images/202612281238558610000-"
            "MacCatalyst27.3V1.0(1)-00533A601B-C17(UU18)-WM.jpg",
            "https://example.com/a.jpg",
            "https://example.com/b(1).jpg",
            "https://example.com/c.jpg",
            "https://example.com/d.jpg",
        ])
        self.assertEqual(api_batch.parse_url_text(""), [])
        self.assertEqual(api_batch.parse_url_text("没有链接"), [])
        self.assertEqual(api_batch.parse_url_text(None), [])
        self.assertEqual(api_batch.parse_url_text(["https://a.example/1.jpg", "https://a.example/1.jpg"]),
                         ["https://a.example/1.jpg"])

    def test_14_run_url_batch_downloads_and_extracts(self):
        with tempfile.TemporaryDirectory(prefix="qcore_url_batch_") as tmp:
            preview_dir = Path(tmp) / "previews"
            text = (
                f"【{self.base('/img/good1.png')}\n"
                f"{self.base('/img/good2.png')}\n"
                f"{self.base('/img/good1.png')}】"
            )
            fetch_events = []
            progress_events = []
            res = api_batch.run_url_batch(
                text, workers=2, timeout=10, preview_dir=str(preview_dir),
                on_fetch=fetch_events.append,
                progress=lambda frac, msg: progress_events.append((frac, msg)),
            )
            self.assertEqual(res["fetch"]["source"], "url_text")
            self.assertEqual(res["fetch"]["pages_fetched"], 0)
            self.assertFalse(res["cancelled"])
            self.assertEqual(len(res["urls"]), 2)
            self.assertEqual(res["summary"]["total"], 2)
            self.assertEqual(res["summary"]["success"], 2)
            self.assertEqual(res["summary"]["failed"], 0)
            by_url = {r["url"]: r for r in res["results"]}
            self.assertEqual(by_url[self.base("/img/good1.png")]["text"], "API-水印-1")
            self.assertEqual(by_url[self.base("/img/good2.png")]["text"], "API-水印-2")
            for rec in res["results"]:
                path = Path(rec.get("preview_path") or "")
                self.assertTrue(path.is_file(), f"预览文件不存在：{path}")
            self.assertEqual(fetch_events[0]["source"], "url_text")
            self.assertEqual(fetch_events[0]["url_count"], 2)
            self.assertTrue(progress_events)

            limited = api_batch.run_url_batch(text, workers=1, timeout=10, max_images=1)
            self.assertEqual(len(limited["urls"]), 1)
            self.assertEqual(limited["summary"]["total"], 1)

            empty_events = []
            empty = api_batch.run_url_batch("没有任何 URL", on_fetch=empty_events.append)
            self.assertEqual(empty["urls"], [])
            self.assertEqual(empty["results"], [])
            self.assertEqual(empty["summary"]["total"], 0)
            self.assertEqual(empty_events[0]["url_count"], 0)

    def test_15_gui_url_text_mode_integration(self):
        if not _tk_usable():
            self.skipTest("当前环境无法创建 Tk 窗口")
        from qcore_watermark.gui.app import WatermarkApp
        with tempfile.TemporaryDirectory(prefix="qcore_url_gui_") as tmp:
            root = tk.Tk()
            root.withdraw()
            try:
                app = WatermarkApp(
                    root, theme_name="light", plugin_dirs=[],
                    default_plugin_dir=str(Path(tmp) / "plugins"),
                    config_path=str(Path(tmp) / "gui_config.json"),
                )
                app._select_tab("api")
                root.update()
                tab = app.tab_widgets["api"]
                # 默认仍为接口分页模式，不影响既有接口配置
                self.assertEqual(tab._source_key(), "api")
                self.assertTrue(tab.api_box.winfo_manager())
                self.assertFalse(tab.url_text_box.winfo_manager())
                # 切到 URL 文本模式
                tab.source_key_var.set("url_text")
                tab._toggle_source()
                root.update()
                self.assertFalse(tab.api_box.winfo_manager())
                self.assertFalse(tab.fields_box.winfo_manager())
                self.assertTrue(tab.url_text_box.winfo_manager())
                self.assertFalse(tab.preview_btn.winfo_manager())
                # 未识别到 URL 时给出内联错误，不启动任务
                tab.url_text.insert("1.0", "没有链接")
                tab._run()
                self.assertIn("未识别到有效的图片 URL", tab.error_var.get())
                self.assertFalse(app.busy)
                # 输入带括号与重复的 URL 文本并提取
                text = (
                    f"【{self.base('/img/good1.png')}\n"
                    f"{self.base('/img/good2.png')}\n"
                    f"{self.base('/img/good1.png')}】"
                )
                tab.url_text.delete("1.0", "end")
                tab.url_text.insert("1.0", text)
                tab._update_url_count()
                self.assertIn("识别到 2 个 URL", tab.url_text_count_var.get())
                tab.workers_var.set("2")
                tab.timeout_var.set("10")
                tab._run()
                deadline = time.time() + 30
                while time.time() < deadline:
                    root.update()
                    if not app.busy and len(tab._results) >= 2:
                        break
                    time.sleep(0.02)
                root.update()
                self.assertEqual(tab.error_var.get(), "")
                self.assertEqual(len(tab._results), 2)
                self.assertEqual(tab._url_total, 2)
                self.assertEqual(tab._last_fetch.get("source"), "url_text")
                self.assertEqual({r["text"] for r in tab._results}, {"API-水印-1", "API-水印-2"})
                self.assertIn("URL 文本", tab.stats_var.get())
                children = tab.tree.get_children()
                tab.tree.selection_set(children[0])
                tab.tree.focus(children[0])
                tab._on_select()
                self.assertIn(tab.result_text.get("1.0", "end-1c").strip(), {"API-水印-1", "API-水印-2"})
                saved = json.loads((Path(tmp) / "gui_config.json").read_text(encoding="utf-8"))
                self.assertEqual(saved["api"]["source_mode"], "url_text")
                self.assertIn("/img/good1.png", saved["api"]["url_text"])
                # 参数校验
                tab.url_text.delete("1.0", "end")
                tab.url_text.insert("1.0", self.base("/img/good1.png"))
                tab.workers_var.set("0")
                tab._run()
                self.assertIn("并发数", tab.error_var.get())
                # 切回接口模式恢复原配置区
                tab.source_key_var.set("api")
                tab._toggle_source()
                root.update()
                self.assertTrue(tab.api_box.winfo_manager())
                self.assertTrue(tab.fields_box.winfo_manager())
                self.assertFalse(tab.url_text_box.winfo_manager())
                self.assertTrue(tab.preview_btn.winfo_manager())
            finally:
                try:
                    if "app" in locals():
                        for widget in list(app.tab_widgets.values()):
                            handler = getattr(widget, "on_close", None)
                            if callable(handler):
                                handler()
                        app._closing = True
                    root.destroy()
                except Exception:  # noqa: BLE001
                    pass


if __name__ == "__main__":
    unittest.main()