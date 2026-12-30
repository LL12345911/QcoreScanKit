"""接口批量提取水印：按配置请求接口、解析分页与图片 URL 字段、下载图片并提取水印。

本模块只依赖标准库 + Pillow/NumPy（项目既有依赖），不引入额外第三方库。

典型用法::

    from qcore_watermark import api_batch

    cfg = api_batch.ApiBatchConfig(
        url_template="https://example.com/api/list?page={page}&page_size={page_size}",
        data_path="data.list",
        url_field="images",
        separator=",",
    )
    result = api_batch.run_api_batch(cfg)
    for record in result["results"]:
        print(record["url"], record["status"], record.get("text"))

字段路径语法：
- 点号：``data.list``、``data.pageInfo.total``
- 数组下标：``data.list[0].images``
- 方括号字符串键：``data["list"]``、``data['image-url']``
- 根节点：留空、``$`` 或 ``.``

分页方式（``pagination_mode``）：
- ``auto``：URL/请求体包含 ``{page}`` 或 ``{offset}`` 占位符时按占位符分页，否则追加查询参数分页；
- ``template``：替换 URL 与 POST JSON 请求体中的 ``{page}``、``{page_size}``、``{offset}``；
- ``query``：在 URL 查询参数中追加/替换页码与每页数量参数；
- ``none``：只请求一页（起始页）。
"""

from __future__ import annotations

import copy
import gzip
import io
import json
import re
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from PIL import Image

from . import watermark

DEFAULT_USER_AGENT = "QcoreScanKit-Watermark/1.2"
MAX_JSON_BYTES = 32 * 1024 * 1024
MAX_IMAGE_BYTES = 64 * 1024 * 1024
HARD_MAX_PAGES = 10000

_SENSITIVE_QUERY_KEYS = {
    "token", "access_token", "refresh_token", "api_key", "apikey", "key",
    "sign", "signature", "auth", "authorization", "password", "secret",
}

LogCallback = Optional[Callable[[str], None]]
ProgressCallback = Optional[Callable[[float, str], None]]
RecordCallback = Optional[Callable[[Dict[str, Any]], None]]


class ApiBatchError(Exception):
    """接口批量提取过程中的可读错误。"""


class ApiFieldPathError(ApiBatchError):
    """JSON 字段路径解析失败。"""


class ApiHttpError(ApiBatchError):
    """HTTP 请求返回非 2xx 状态码。"""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = int(status)


class ApiBatchCancelled(ApiBatchError):
    """用户取消任务。"""


@dataclass
class ApiBatchConfig:
    """接口批量提取配置。

    Attributes:
        url_template: 接口地址，支持 ``{page}``、``{page_size}``、``{offset}`` 占位符。
        method: HTTP 方法，支持 GET / POST。
        headers: 请求头字典，或 ``Key: Value`` 多行文本。
        body_template: POST JSON 请求体模板（可包含分页占位符）。
        pagination_mode: ``auto`` / ``template`` / ``query`` / ``none``。
        start_page: 起始页码（默认 1，可设为 0）。
        page_size: 每页数量，供 ``{page_size}`` 与查询参数使用。
        max_pages: 最大请求页数，0 表示不限制（自动直到空页/重复页或接口字段判定结束）。
        page_param: ``query`` 模式下的页码查询参数名，默认 ``page``。
        page_size_param: ``query`` 模式下的每页数量参数名，默认 ``page_size``。
        total_pages_path: 响应中的总页数字段路径（可选），例如 ``data.totalPages``。
        total_count_path: 响应中的总记录数字段路径（可选），例如 ``TotalAccount``；按页大小计算何时停止。
        has_more_path: 响应中的“是否还有下一页”字段路径（可选），例如 ``data.hasMore``。
        data_path: 数据列表字段路径，留空表示响应根节点。
        url_field: 每个数据项中的图片 URL 字段路径，可含多个 URL；若数据项本身就是字符串可留空。
        separator: 多个 URL 的分隔符；支持 ``\\n``、``\\t`` 写法，留空表示整个值为一个 URL。
        timeout: 单次 HTTP 请求超时秒数。
        workers: 下载并提取图片的并发线程数（1..16）。
        max_images: 最多处理多少张图片，0 表示不限制。
        download_with_headers: 下载图片时是否携带接口请求头（鉴权图片需要）。
    """

    url_template: str = ""
    method: str = "GET"
    headers: Any = ""
    body_template: str = ""
    pagination_mode: str = "auto"
    start_page: int = 1
    page_size: int = 20
    max_pages: int = 0
    page_param: str = "page"
    page_size_param: str = "page_size"
    total_pages_path: str = ""
    total_count_path: str = ""
    has_more_path: str = ""
    data_path: str = ""
    url_field: str = ""
    separator: str = ","
    timeout: float = 15.0
    workers: int = 4
    max_images: int = 0
    download_with_headers: bool = False

    def normalized(self) -> "ApiBatchConfig":
        """返回校验并规范化后的配置副本；不修改原对象。"""
        return _validate_config(self)


# ---------------------------------------------------------------------- 路径与 URL 工具
def get_by_path(data: Any, path: str) -> Any:
    """按字段路径从 JSON 数据中取值。

    支持 ``data.list``、``data.pageInfo.total``、``data.list[0].url``、
    ``data["image-url"]``；路径为空、``$`` 或 ``.`` 时返回 ``data`` 本身。

    Args:
        data: 已解析的 JSON 数据。
        path: 字段路径。

    Returns:
        路径对应的值。

    Raises:
        ApiFieldPathError: 路径格式错误或字段/下标不存在。
    """
    tokens = _parse_field_path(path)
    current = data
    walked: List[str] = []
    for token in tokens:
        walked.append(str(token))
        if isinstance(token, int):
            if isinstance(current, list) and -len(current) <= token < len(current):
                current = current[token]
            else:
                where = ".".join(walked[:-1]) or "根节点"
                raise ApiFieldPathError(f"字段路径 {path!r} 解析失败：{where} 中不存在下标 [{token}]")
        else:
            if isinstance(current, dict) and token in current:
                current = current[token]
            else:
                where = ".".join(walked[:-1]) or "根节点"
                raise ApiFieldPathError(f"字段路径 {path!r} 解析失败：{where} 中不存在字段 {token!r}")
    return current


def _parse_field_path(path: Any) -> List[Any]:
    text = str(path).strip() if path is not None else ""
    if text in ("", "$", "."):
        return []
    if text.startswith("$"):
        text = text[1:]
    tokens: List[Any] = []
    i = 0
    length = len(text)
    while i < length:
        ch = text[i]
        if ch == ".":
            i += 1
            continue
        if ch == "[":
            end = text.find("]", i)
            if end < 0:
                raise ApiFieldPathError(f"字段路径 {path!r} 格式错误：缺少右方括号 ]")
            inner = text[i + 1:end].strip().strip("'\"")
            if inner == "":
                raise ApiFieldPathError(f"字段路径 {path!r} 格式错误：方括号内容为空")
            if re.fullmatch(r"-?\d+", inner):
                tokens.append(int(inner))
            else:
                tokens.append(inner)
            i = end + 1
            continue
        j = i
        while j < length and text[j] not in ".[":
            j += 1
        key = text[i:j].strip()
        if key:
            tokens.append(key)
        i = j
    return tokens


def split_url_values(value: Any, separator: str = ",") -> List[str]:
    """把字段值拆分为多个 URL 原始字符串。

    Args:
        value: 字段值，可为字符串、字符串列表/元组或 None。
        separator: 分隔符；支持 ``\\n``、``\\t``、``\\r`` 转义；``空格``/``space``/``\\s``
            表示按任意空白分割；留空表示整个字符串是一个 URL。

    Returns:
        去空白后的非空字符串列表（尚未校验 URL 合法性）。
    """
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        out: List[str] = []
        for item in value:
            out.extend(split_url_values(item, separator))
        return out
    if isinstance(value, dict):
        return []
    if not isinstance(value, str):
        value = str(value)
    if not value.strip():
        return []
    sep = "" if separator is None else str(separator)
    sep = sep.replace("\\r", "\r").replace("\\n", "\n").replace("\\t", "\t")
    if sep in ("\\s", "空格", "space", "<space>") or sep.strip().lower() == "space":
        parts = re.split(r"\s+", value)
    elif sep == "":
        parts = [value]
    else:
        parts = value.split(sep)
    return [part.strip() for part in parts if part.strip()]


def normalize_image_url(raw: str, base_url: str = "") -> Optional[str]:
    """规范化图片地址：去引号空白、补全相对地址、编码空格/控制字符，仅接受 http/https。"""
    text = str(raw or "").strip().strip("\"'").strip()
    if not text:
        return None
    try:
        absolute = urllib.parse.urljoin(base_url, text) if base_url else text
        absolute = sanitize_url(absolute)
        parts = urllib.parse.urlsplit(absolute)
    except ValueError:
        return None
    if parts.scheme.lower() not in ("http", "https") or not parts.netloc:
        return None
    return absolute


def sanitize_url(url: str) -> str:
    """清理并规范化 URL，使空格、中文、控制字符等可被 HTTP 客户端安全发送。

    例如接口地址中的查询参数值包含日期时间空格
    ``Etime=2026-12-31 23:59:59`` 时会自动编码为
    ``Etime=2026-12-31%2023%3A59%3A59``，避免 urllib 报
    ``URL can't contain control characters``。
    """
    text = str(url or "").strip()
    if not text:
        return ""
    # 去掉换行、制表、NUL 等控制字符；保留普通空格交给后续百分号编码
    text = "".join(ch for ch in text if ord(ch) >= 32 and ch != "\x7f")
    try:
        parts = urllib.parse.urlsplit(text)
    except ValueError:
        return text
    path = urllib.parse.quote(parts.path, safe="/:@!$&'()*+,;=-._~%")
    if parts.query:
        try:
            pairs = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
            query = urllib.parse.urlencode(
                pairs, doseq=True, quote_via=urllib.parse.quote, safe="",
            )
        except Exception:  # noqa: BLE001
            query = urllib.parse.quote(parts.query, safe="=&+%:/,;@-._~")
    else:
        query = ""
    fragment = urllib.parse.quote(parts.fragment, safe="=&+%:/,;@-._~")
    return urllib.parse.urlunsplit((parts.scheme, parts.netloc, path, query, fragment))



_TRAILING_URL_PUNCTUATION = ".,;:!?，。；：！？、】」』》>\"'`"


def parse_url_text(text: Any) -> List[str]:
    """从任意文本中提取 http/https 图片 URL，按出现顺序去重。

    支持每行一个 URL，也支持从整段文本或 ``【...】`` 括注中自动识别链接；
    URL 内部的成对括号（例如 ``V1.0(1)``、``(UU18)``）会完整保留，
    末尾不配对的右括号与中英文标点会被自动去除。

    Args:
        text: 任意文本、URL 列表或单个 URL 字符串。

    Returns:
        去重后的合法 http/https URL 列表。
    """
    if text is None:
        return []
    if isinstance(text, (list, tuple)):
        source = "\n".join(str(item) for item in text if item is not None)
    else:
        source = str(text)
    urls: List[str] = []
    seen = set()
    pattern = r"https?://[^\s<>\"'`，。；：！？、】」』》〈《【（）]+"
    for match in re.findall(pattern, source, flags=re.IGNORECASE):
        # 同一段文本里若有多个 URL 紧挨着（中间只有逗号或括号），按下一处 http(s):// 拆开。
        for raw in re.split(r"(?=https?://)", match, flags=re.IGNORECASE):
            candidate = raw.strip()
            while candidate:
                last = candidate[-1]
                if last in _TRAILING_URL_PUNCTUATION:
                    candidate = candidate[:-1]
                    continue
                if last in ")]}" and candidate.count(last) > candidate.count({")": "(", "]": "[", "}": "{"}[last]):
                    candidate = candidate[:-1]
                    continue
                break
            if not candidate:
                continue
            candidate = sanitize_url(candidate)
            try:
                parts = urllib.parse.urlsplit(candidate)
            except ValueError:
                continue
            if parts.scheme.lower() not in ("http", "https") or not parts.netloc:
                continue
            if candidate in seen:
                continue
            seen.add(candidate)
            urls.append(candidate)
    return urls

def extract_page_urls(payload: Any, data_path: str = "", url_field: str = "",
                      separator: str = ",", base_url: str = "") -> Tuple[List[str], int]:
    """从单页 JSON 响应中提取图片 URL。

    Args:
        payload: 单页 JSON 响应对象。
        data_path: 数据列表字段路径；留空表示响应根节点。
        url_field: 每个数据项中的 URL 字段路径；数据项本身为 URL 字符串时可留空。
        separator: 多个 URL 的分隔符。
        base_url: 当前接口地址，用于把相对 URL 补全为绝对地址。

    Returns:
        ``(urls, item_count)``：本页提取到的绝对 URL 列表（保留原始顺序、未去重）与数据项数量。

    Raises:
        ApiBatchError: 数据字段/URL 字段配置与响应结构不匹配。
    """
    try:
        container = get_by_path(payload, data_path)
    except ApiFieldPathError as exc:
        raise ApiBatchError(f"响应数据字段解析失败：{exc}") from exc

    if isinstance(container, list):
        items = container
    elif isinstance(container, dict):
        if not str(url_field or "").strip():
            raise ApiBatchError(
                "响应数据项是对象，请在“图片URL字段”中填写包含图片地址的字段名（例如 imageUrl）"
            )
        items = [container]
    elif isinstance(container, str):
        items = [container]
    else:
        items = [container]

    urls: List[str] = []
    for item in items:
        value = item
        field = str(url_field or "").strip()
        if field:
            if isinstance(item, (dict, list)):
                try:
                    value = get_by_path(item, field)
                except ApiFieldPathError:
                    # 个别数据项可能缺失该字段，跳过该项；整页都缺失时会返回 0 个 URL
                    continue
            elif isinstance(item, str):
                # 数据项本身是 URL 字符串（例如 data.urls 直接是字符串列表），忽略 url_field
                value = item
            else:
                continue
        elif isinstance(item, dict):
            raise ApiBatchError(
                "响应数据项是对象，请在“图片URL字段”中填写包含图片地址的字段名（例如 imageUrl）"
            )
        for raw in split_url_values(value, separator):
            normalized = normalize_image_url(raw, base_url)
            if normalized:
                urls.append(normalized)
    return urls, len(items)


def parse_headers(headers: Any) -> Dict[str, str]:
    """解析请求头：支持 dict 或每行 ``Key: Value`` 的文本。"""
    if isinstance(headers, dict):
        return {str(k).strip(): str(v).strip() for k, v in headers.items() if str(k).strip()}
    result: Dict[str, str] = {}
    for line_no, raw in enumerate(str(headers or "").splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if ":" not in line:
            raise ApiBatchError(f"请求头第 {line_no} 行格式错误：{line!r}，应为 Key: Value")
        key, value = line.split(":", 1)
        key = key.strip()
        if not key:
            raise ApiBatchError(f"请求头第 {line_no} 行格式错误：缺少字段名")
        result[key] = value.strip()
    return result


def redact_url(url: str) -> str:
    """隐藏 URL 查询参数中的敏感信息，便于安全写入日志。"""
    try:
        parts = urllib.parse.urlsplit(url)
        if not parts.query:
            return url
        pairs = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
        redacted = []
        for key, value in pairs:
            if key.lower() in _SENSITIVE_QUERY_KEYS:
                value = "***"
            redacted.append((key, value))
        return urllib.parse.urlunsplit((
            parts.scheme, parts.netloc, parts.path, urllib.parse.urlencode(redacted), parts.fragment,
        ))
    except Exception:  # noqa: BLE001
        return url


# ---------------------------------------------------------------------- 配置校验与分页计算
def _validate_config(config: ApiBatchConfig) -> ApiBatchConfig:
    if not isinstance(config, ApiBatchConfig):
        raise ApiBatchError("配置类型错误：需要 ApiBatchConfig")
    cfg = copy.deepcopy(config)
    cfg.url_template = str(cfg.url_template or "").strip()
    if not cfg.url_template:
        raise ApiBatchError("请填写接口请求地址")
    if any(ch in cfg.url_template for ch in ("\n", "\r")):
        raise ApiBatchError("接口请求地址不能包含换行符")
    cfg.method = str(cfg.method or "GET").strip().upper()
    if cfg.method not in ("GET", "POST"):
        raise ApiBatchError(f"不支持的请求方法：{cfg.method}（仅支持 GET / POST）")
    cfg.pagination_mode = str(cfg.pagination_mode or "auto").strip().lower()
    if cfg.pagination_mode not in ("auto", "template", "query", "none"):
        raise ApiBatchError(f"不支持的分页方式：{cfg.pagination_mode}")
    try:
        cfg.start_page = int(cfg.start_page)
        cfg.page_size = int(cfg.page_size)
        cfg.max_pages = int(cfg.max_pages)
        cfg.max_images = int(cfg.max_images)
        cfg.workers = int(cfg.workers)
        cfg.timeout = float(cfg.timeout)
    except (TypeError, ValueError) as exc:
        raise ApiBatchError("分页/超时/并发参数必须是数字") from exc
    if cfg.start_page < 0:
        raise ApiBatchError("起始页码不能小于 0")
    if cfg.page_size < 1:
        raise ApiBatchError("每页数量必须大于等于 1")
    if cfg.max_pages < 0:
        raise ApiBatchError("最大页数不能小于 0（0 表示不限制）")
    if cfg.max_images < 0:
        raise ApiBatchError("最大图片数量不能小于 0（0 表示不限制）")
    if cfg.timeout <= 0:
        raise ApiBatchError("请求超时时间必须大于 0 秒")
    if cfg.workers < 1:
        raise ApiBatchError("并发数必须大于等于 1")
    if cfg.workers > 16:
        cfg.workers = 16
    cfg.page_param = str(cfg.page_param or "page").strip() or "page"
    cfg.page_size_param = str(cfg.page_size_param or "").strip()
    cfg.data_path = str(cfg.data_path or "").strip()
    cfg.url_field = str(cfg.url_field or "").strip()
    cfg.separator = "" if cfg.separator is None else str(cfg.separator)
    cfg.total_pages_path = str(cfg.total_pages_path or "").strip()
    cfg.total_count_path = str(cfg.total_count_path or "").strip()
    cfg.has_more_path = str(cfg.has_more_path or "").strip()
    cfg.body_template = str(cfg.body_template or "")
    cfg.headers = parse_headers(cfg.headers)  # type: ignore[assignment]

    resolved_mode = _resolve_pagination_mode(cfg)
    sample = sanitize_url(_substitute_placeholders(cfg.url_template, cfg.start_page, cfg.page_size, cfg.start_page))
    parsed = urllib.parse.urlsplit(sample)
    if parsed.scheme.lower() not in ("http", "https") or not parsed.netloc:
        raise ApiBatchError(f"接口地址必须是 http/https 地址：{cfg.url_template!r}")
    if resolved_mode == "template":
        has_page_placeholder = any(
            token in cfg.url_template or (cfg.method == "POST" and token in cfg.body_template)
            for token in ("{page}", "{offset}")
        )
        if not has_page_placeholder:
            raise ApiBatchError(
                "分页方式为占位符，但接口地址/请求体中未找到 {page} 或 {offset} 占位符"
            )
    if cfg.method == "POST" and cfg.body_template.strip():
        body_text = _substitute_placeholders(cfg.body_template, cfg.start_page, cfg.page_size, cfg.start_page)
        try:
            json.loads(body_text)
        except json.JSONDecodeError as exc:
            raise ApiBatchError(f"POST 请求体模板替换后不是合法 JSON：{exc}") from exc
    return cfg


def _resolve_pagination_mode(cfg: ApiBatchConfig) -> str:
    mode = cfg.pagination_mode
    if mode != "auto":
        return mode
    has_placeholder = any(
        token in cfg.url_template or (cfg.method == "POST" and token in cfg.body_template)
        for token in ("{page}", "{offset}")
    )
    return "template" if has_placeholder else "query"


def _substitute_placeholders(text: str, page: int, page_size: int, start_page: int) -> str:
    offset = (page - start_page) * page_size
    return (
        text.replace("{page}", str(page))
        .replace("{page_size}", str(page_size))
        .replace("{offset}", str(offset))
    )


def _build_request_for_page(cfg: ApiBatchConfig, page: int) -> Tuple[str, Optional[bytes]]:
    mode = _resolve_pagination_mode(cfg)
    url = cfg.url_template
    body_text = cfg.body_template if cfg.method == "POST" else ""

    if mode == "template":
        url = _substitute_placeholders(url, page, cfg.page_size, cfg.start_page)
        if body_text:
            body_text = _substitute_placeholders(body_text, page, cfg.page_size, cfg.start_page)
    elif mode == "query":
        parts = urllib.parse.urlsplit(url)
        pairs = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
        pairs = [(k, v) for k, v in pairs if k != cfg.page_param]
        pairs.append((cfg.page_param, str(page)))
        if cfg.page_size_param:
            pairs = [(k, v) for k, v in pairs if k != cfg.page_size_param]
            pairs.append((cfg.page_size_param, str(cfg.page_size)))
        url = urllib.parse.urlunsplit((
            parts.scheme, parts.netloc, parts.path, urllib.parse.urlencode(pairs), parts.fragment,
        ))

    body_bytes: Optional[bytes] = None
    if cfg.method == "POST":
        if not body_text.strip():
            body_text = "{}"
        body_bytes = body_text.encode("utf-8")
    return sanitize_url(url), body_bytes


# ---------------------------------------------------------------------- HTTP 请求
def _is_cancelled(cancel_event: Optional[threading.Event]) -> bool:
    return bool(cancel_event is not None and cancel_event.is_set())


def _sleep_with_cancel(seconds: float, cancel_event: Optional[threading.Event]) -> None:
    if cancel_event is not None:
        if cancel_event.wait(seconds):
            raise ApiBatchCancelled("任务已取消")
    else:
        time.sleep(seconds)


def _has_header(headers: Dict[str, str], name: str) -> bool:
    target = name.lower()
    return any(str(k).lower() == target for k in headers)


def _read_response_bytes(resp: Any, limit: int, cancel_event: Optional[threading.Event],
                         context: str) -> bytes:
    """分块读取响应并在块间检查取消，避免慢速下载时取消要等到整包读完。"""
    chunks: list[bytes] = []
    total = 0
    chunk_size = 64 * 1024
    while True:
        if _is_cancelled(cancel_event):
            raise ApiBatchCancelled("任务已取消")
        remaining = limit + 1 - total
        chunk = resp.read(min(chunk_size, max(1, remaining)))
        if not chunk:
            break
        chunks.append(chunk)
        total += len(chunk)
        if total > limit:
            raise ApiBatchError(f"{context}失败：响应内容超过上限 {limit // (1024 * 1024)} MB")
    if _is_cancelled(cancel_event):
        raise ApiBatchCancelled("任务已取消")
    return b"".join(chunks)


def _fetch_bytes(url: str, *, method: str = "GET", headers: Optional[Dict[str, str]] = None,
                 body: Optional[bytes] = None, timeout: float = 15.0, limit: int = MAX_JSON_BYTES,
                 cancel_event: Optional[threading.Event] = None, retries: int = 1,
                 context: str = "请求") -> Tuple[bytes, str]:
    """发起 HTTP 请求并返回 ``(body_bytes, charset)``；失败抛出 ApiHttpError/ApiBatchError。"""
    request_headers: Dict[str, str] = {"User-Agent": DEFAULT_USER_AGENT}
    if headers:
        request_headers.update(headers)
    if body is not None and not _has_header(request_headers, "Content-Type"):
        request_headers["Content-Type"] = "application/json; charset=utf-8"
    if not _has_header(request_headers, "Accept"):
        request_headers["Accept"] = "application/json, text/plain, */*"

    last_error: Optional[Exception] = None
    for attempt in range(max(0, int(retries)) + 1):
        if _is_cancelled(cancel_event):
            raise ApiBatchCancelled("任务已取消")
        req = urllib.request.Request(url, data=body, headers=request_headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = _read_response_bytes(resp, limit, cancel_event, context)
                encoding = (resp.headers.get("Content-Encoding") or "").lower()
                if encoding == "gzip" and raw:
                    try:
                        raw = gzip.decompress(raw)
                    except OSError:
                        pass
                charset = resp.headers.get_content_charset() or "utf-8"
                return raw, charset
        except urllib.error.HTTPError as exc:
            status = int(exc.code)
            snippet = ""
            try:
                snippet = exc.read(512).decode("utf-8", errors="replace").strip().replace("\n", " ")
            except Exception:  # noqa: BLE001
                pass
            finally:
                try:
                    exc.close()
                except Exception:  # noqa: BLE001
                    pass
            message = f"HTTP {status} {exc.reason}"
            if snippet:
                message += f"，响应片段：{snippet[:300]}"
            if status >= 500 and attempt < int(retries):
                last_error = ApiHttpError(status, message)
                _sleep_with_cancel(0.35, cancel_event)
                continue
            raise ApiHttpError(status, message) from exc
        except (urllib.error.URLError, socket.timeout, TimeoutError, OSError) as exc:
            reason = getattr(exc, "reason", exc)
            message = f"网络请求失败：{reason}"
            last_error = ApiBatchError(message)
            if attempt < int(retries):
                _sleep_with_cancel(0.35, cancel_event)
                continue
            raise ApiBatchError(message) from exc
    raise last_error if last_error is not None else ApiBatchError(f"{context}失败")


def _request_json(cfg: ApiBatchConfig, page: int,
                  cancel_event: Optional[threading.Event] = None) -> Tuple[Any, str]:
    url, body = _build_request_for_page(cfg, page)
    raw, charset = _fetch_bytes(
        url, method=cfg.method, headers=dict(cfg.headers or {}), body=body,
        timeout=cfg.timeout, limit=MAX_JSON_BYTES, cancel_event=cancel_event,
        retries=1, context=f"第 {page} 页请求",
    )
    if not raw.strip():
        return None, url
    try:
        text = raw.decode(charset, errors="replace")
    except LookupError:
        text = raw.decode("utf-8", errors="replace")
    try:
        return json.loads(text), url
    except json.JSONDecodeError as exc:
        snippet = text.strip().replace("\n", " ")[:300]
        raise ApiBatchError(f"第 {page} 页响应不是合法 JSON：{exc}；响应片段：{snippet}") from exc


def _parse_bool_like(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    if isinstance(value, str):
        text = value.strip().lower()
        if text in ("true", "1", "yes", "y", "是"):
            return True
        if text in ("false", "0", "no", "n", "否", "", "none", "null"):
            return False
    return bool(value)


def _parse_int_like(value: Any, field_name: str, path: str) -> int:
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value)
    if isinstance(value, str):
        text = value.strip()
        if re.fullmatch(r"-?\d+", text):
            return int(text)
    raise ApiBatchError(f"字段 {path!r}（{field_name}）的值不是整数：{value!r}")


# ---------------------------------------------------------------------- 分页抓取 URL
def fetch_all_image_urls(config: ApiBatchConfig, log: LogCallback = None,
                         progress: ProgressCallback = None,
                         cancel_event: Optional[threading.Event] = None) -> Dict[str, Any]:
    """请求接口所有分页，提取并去重全部图片 URL。

    Args:
        config: 接口批量提取配置。
        log: 日志回调（可选）。
        progress: 进度回调 ``(fraction, text)``；分页阶段 fraction 为 0。
        cancel_event: 取消事件（可选）。

    Returns:
        字典：``urls``（去重后的图片地址列表）、``cancelled``、``info``（页数、停止原因等）。
    """
    cfg = _validate_config(config)
    mode = _resolve_pagination_mode(cfg)

    def emit_log(message: str) -> None:
        if log is not None:
            try:
                log(message)
            except Exception:  # noqa: BLE001
                pass

    def emit_progress(fraction: float, text: str) -> None:
        if progress is not None:
            try:
                progress(fraction, text)
            except Exception:  # noqa: BLE001
                pass

    page = cfg.start_page
    pages_fetched = 0
    urls: List[str] = []
    seen: Dict[str, None] = {}
    warnings: List[str] = []
    stop_reason = "single" if mode == "none" else "empty"
    cancelled = False
    truncated = False
    max_pages = cfg.max_pages if cfg.max_pages > 0 else HARD_MAX_PAGES

    while True:
        if _is_cancelled(cancel_event):
            cancelled = True
            stop_reason = "cancelled"
            break
        if pages_fetched >= max_pages:
            truncated = True
            stop_reason = "max_pages"
            emit_log(f"已达到最大页数限制（{max_pages} 页），停止分页")
            break

        try:
            request_url, _ = _build_request_for_page(cfg, page)
            emit_log(f"请求第 {page} 页：{redact_url(request_url)}")
            emit_progress(0.0, f"正在请求第 {page} 页…")
            payload, request_url = _request_json(cfg, page, cancel_event)
        except ApiBatchCancelled:
            cancelled = True
            stop_reason = "cancelled"
            break
        except ApiHttpError as exc:
            # 很多接口在超过最后一页后返回 400/404/422；已成功取到前面页时按分页结束处理
            if pages_fetched > 0 and mode != "none" and exc.status in (400, 404, 416, 422) \
                    and not cfg.total_pages_path and not cfg.has_more_path:
                warnings.append(f"第 {page} 页返回 HTTP {exc.status}，按接口分页结束处理")
                emit_log(warnings[-1])
                stop_reason = "http_end"
                break
            raise ApiBatchError(f"第 {page} 页请求失败：{exc}") from exc
        except ApiBatchError as exc:
            raise ApiBatchError(f"第 {page} 页请求失败：{exc}") from exc

        if payload is None:
            if pages_fetched == 0:
                raise ApiBatchError(f"第 {page} 页响应内容为空")
            stop_reason = "empty"
            emit_log(f"第 {page} 页响应为空，分页结束")
            break

        pages_fetched += 1
        try:
            page_urls, item_count = extract_page_urls(
                payload, cfg.data_path, cfg.url_field, cfg.separator, request_url,
            )
        except ApiBatchError as exc:
            raise ApiBatchError(f"第 {page} 页解析失败：{exc}") from exc

        emit_log(f"第 {page} 页解析完成：数据项 {item_count} 个，图片 URL {len(page_urls)} 个")

        total_pages_value: Optional[int] = None
        if cfg.total_pages_path:
            try:
                raw_total = get_by_path(payload, cfg.total_pages_path)
            except ApiFieldPathError as exc:
                raise ApiBatchError(f"第 {page} 页解析总页数字段失败：{exc}") from exc
            total_pages_value = _parse_int_like(raw_total, "总页数", cfg.total_pages_path)

        total_count_value: Optional[int] = None
        if cfg.total_count_path:
            try:
                raw_count = get_by_path(payload, cfg.total_count_path)
            except ApiFieldPathError as exc:
                raise ApiBatchError(f"第 {page} 页解析总记录数字段失败：{exc}") from exc
            total_count_value = _parse_int_like(raw_count, "总记录数", cfg.total_count_path)

        has_more_value: Optional[bool] = None
        if cfg.has_more_path:
            try:
                raw_more = get_by_path(payload, cfg.has_more_path)
            except ApiFieldPathError as exc:
                raise ApiBatchError(f"第 {page} 页解析“是否还有下一页”字段失败：{exc}") from exc
            has_more_value = _parse_bool_like(raw_more)

        if not page_urls:
            if pages_fetched == 1:
                stop_reason = "empty"
                emit_log("接口返回的数据中未提取到图片 URL，请检查数据字段、图片URL字段与分隔符")
            else:
                stop_reason = "empty"
                emit_log(f"第 {page} 页未提取到图片 URL，分页结束")
            break

        new_urls: List[str] = []
        for u in page_urls:
            if u in seen:
                continue
            seen[u] = None
            new_urls.append(u)
        if not new_urls:
            stop_reason = "repeated"
            emit_log(f"第 {page} 页图片 URL 均已在之前出现（可能接口忽略分页参数），停止分页")
            break

        for u in new_urls:
            urls.append(u)
            if cfg.max_images > 0 and len(urls) >= cfg.max_images:
                truncated = True
                stop_reason = "max_images"
                emit_log(f"已达到最大图片数量限制（{cfg.max_images} 张），停止获取")
                break
        if stop_reason == "max_images":
            break

        if mode == "none":
            stop_reason = "single"
            break

        reached_total = False
        if total_pages_value is not None:
            if total_pages_value <= 0:
                reached_total = True
                stop_reason = "total_pages"
            elif total_pages_value <= page:
                reached_total = True
                stop_reason = "total_pages"
        if reached_total:
            break

        if total_count_value is not None:
            fetched_span = (page - cfg.start_page + 1) * max(1, cfg.page_size)
            if total_count_value <= 0 or fetched_span >= total_count_value:
                stop_reason = "total_count"
                emit_log(f"已请求 {fetched_span} 条，达到接口总记录数 {total_count_value}，分页结束")
                break

        if has_more_value is False:
            stop_reason = "has_more"
            emit_log("接口返回“没有更多下一页”，分页结束")
            break

        page += 1

    info: Dict[str, Any] = {
        "pages_fetched": pages_fetched,
        "url_count": len(urls),
        "stop_reason": stop_reason,
        "truncated": truncated,
        "cancelled": cancelled,
        "warnings": warnings,
        "pagination_mode": mode,
        "start_page": cfg.start_page,
        "page_size": cfg.page_size,
    }
    return {"urls": urls, "cancelled": cancelled, "info": info}


def preview_first_page(config: ApiBatchConfig, log: LogCallback = None,
                       cancel_event: Optional[threading.Event] = None) -> Dict[str, Any]:
    """只请求起始页并返回解析结果，用于在界面中验证字段路径和分隔符。"""
    cfg = _validate_config(config)
    page = cfg.start_page

    def emit_log(message: str) -> None:
        if log is not None:
            try:
                log(message)
            except Exception:  # noqa: BLE001
                pass

    request_url, _ = _build_request_for_page(cfg, page)
    emit_log(f"预览第 {page} 页：{redact_url(request_url)}")
    payload, request_url = _request_json(cfg, page, cancel_event)
    if payload is None:
        raise ApiBatchError(f"第 {page} 页响应内容为空")
    try:
        page_urls, item_count = extract_page_urls(
            payload, cfg.data_path, cfg.url_field, cfg.separator, request_url,
        )
    except ApiBatchError as exc:
        raise ApiBatchError(f"第 {page} 页解析失败：{exc}") from exc
    deduped: List[str] = []
    seen: Dict[str, None] = {}
    for u in page_urls:
        if u not in seen:
            seen[u] = None
            deduped.append(u)
    emit_log(f"预览完成：数据项 {item_count} 个，提取到图片 URL {len(deduped)} 个")
    return {"page": page, "item_count": item_count, "urls": deduped, "raw_url_count": len(page_urls)}


# ---------------------------------------------------------------------- 下载与提取
def download_image(url: str, headers: Optional[Dict[str, str]] = None,
                   timeout: float = 15.0, cancel_event: Optional[threading.Event] = None) -> bytes:
    """下载图片字节；失败抛出 ApiBatchError / ApiHttpError / ApiBatchCancelled。"""
    request_headers = {"Accept": "image/avif,image/webp,image/png,image/jpeg,image/*,*/*;q=0.8"}
    if headers:
        request_headers.update(headers)
    if not _has_header(request_headers, "Accept"):
        request_headers["Accept"] = "image/*,*/*;q=0.8"
    raw, _charset = _fetch_bytes(
        url, method="GET", headers=request_headers, timeout=timeout,
        limit=MAX_IMAGE_BYTES, cancel_event=cancel_event, retries=1, context="图片下载",
    )
    if not raw:
        raise ApiBatchError("图片内容为空")
    return raw


def _save_preview_image(img: Image.Image, preview_dir: str, index: int) -> str:
    """把已下载图片保存为界面预览用的缩略图，返回本地路径；失败返回空串。"""
    try:
        folder = Path(preview_dir)
        folder.mkdir(parents=True, exist_ok=True)
        thumb = img.copy()
        thumb.thumbnail((960, 960))
        if thumb.mode == "RGBA":
            canvas = Image.new("RGB", thumb.size, (241, 245, 249))
            canvas.paste(thumb, mask=thumb.split()[3])
            thumb = canvas
        elif thumb.mode != "RGB":
            thumb = thumb.convert("RGB")
        target = folder / f"api_{index:05d}.jpg"
        thumb.save(target, "JPEG", quality=88)
        return str(target)
    except Exception:  # noqa: BLE001
        return ""


_IMAGE_FORMAT_EXT = {
    "JPEG": ".jpg", "JPG": ".jpg", "PNG": ".png", "WEBP": ".webp", "BMP": ".bmp",
    "GIF": ".gif", "TIFF": ".tiff", "TIF": ".tiff",
}


def _save_download_image(data: bytes, img: Image.Image, preview_dir: str, index: int) -> str:
    """把下载的原始图片字节保存到预览缓存目录，供“保存图片到本地”使用；失败返回空串。"""
    try:
        folder = Path(preview_dir)
        folder.mkdir(parents=True, exist_ok=True)
        fmt = str(getattr(img, "format", "") or "").upper()
        ext = _IMAGE_FORMAT_EXT.get(fmt)
        if ext:
            target = folder / f"api_{index:05d}{ext}"
            target.write_bytes(data)
        else:
            target = folder / f"api_{index:05d}.png"
            img.save(target, "PNG")
        return str(target)
    except Exception:  # noqa: BLE001
        return ""


def _process_one(index: int, url: str, cfg: ApiBatchConfig, download_headers: Dict[str, str],
                 cancel_event: Optional[threading.Event],
                 preview_dir: Optional[str] = None) -> Dict[str, Any]:
    started = time.perf_counter()
    record: Dict[str, Any] = {
        "index": index,
        "url": url,
        "status": "失败",
        "text": "",
        "algorithm": None,
        "algorithm_name": "",
        "extended": False,
        "confidence": 0.0,
        "frame_bits": 0,
        "block_count": 0,
        "width": 0,
        "height": 0,
        "size_bytes": 0,
        "elapsed_ms": 0,
        "error": "",
        "preview_path": "",
        "download_path": "",
    }
    try:
        if _is_cancelled(cancel_event):
            raise ApiBatchCancelled("任务已取消")
        data = download_image(url, download_headers, cfg.timeout, cancel_event)
        record["size_bytes"] = len(data)
        if _is_cancelled(cancel_event):
            raise ApiBatchCancelled("任务已取消")
        with Image.open(io.BytesIO(data)) as img:
            width, height = img.size
            record["width"] = int(width)
            record["height"] = int(height)
            img.load()
            if _is_cancelled(cancel_event):
                raise ApiBatchCancelled("任务已取消")
            if preview_dir:
                record["preview_path"] = _save_preview_image(img, preview_dir, index)
                record["download_path"] = _save_download_image(data, img, preview_dir, index)
            result = watermark.extract(
                img, error_on_failure=True,
                cancel=(lambda: _is_cancelled(cancel_event)) if cancel_event is not None else None,
            )
        if _is_cancelled(cancel_event):
            raise ApiBatchCancelled("任务已取消")
        if result is None:  # pragma: no cover - error_on_failure=True 时不会返回 None
            raise ApiBatchError("未检测到水印")
        record["status"] = "成功"
        record["text"] = result.text
        record["algorithm"] = int(result.algorithm)
        record["algorithm_name"] = "标准 DCT" if int(result.algorithm) == watermark.ALGO_DCT else "抗攻击盲水印"
        record["extended"] = bool(result.extended)
        record["confidence"] = float(result.confidence)
        record["frame_bits"] = int(result.frame_bits)
        record["block_count"] = int(result.block_count)
    except ApiBatchCancelled as exc:
        record["status"] = "已取消"
        record["error"] = str(exc)
    except ApiHttpError as exc:
        record["status"] = "失败"
        record["error"] = f"下载失败：{exc}"
    except ApiBatchError as exc:
        if _is_cancelled(cancel_event):
            record["status"] = "已取消"
            record["error"] = "任务已取消"
        else:
            record["status"] = "失败"
            record["error"] = str(exc)
    except Exception as exc:  # noqa: BLE001
        if _is_cancelled(cancel_event):
            record["status"] = "已取消"
            record["error"] = "任务已取消"
        else:
            message = getattr(exc, "message", str(exc))
            record["status"] = "失败"
            record["error"] = f"处理失败：{message}"
    record["elapsed_ms"] = int((time.perf_counter() - started) * 1000)
    return record


def _emit_safely(callback: Any, *args: Any) -> None:
    """安全调用可选回调，回调异常不影响批量任务。"""
    if callback is None:
        return
    try:
        callback(*args)
    except Exception:  # noqa: BLE001
        pass


def _run_extraction_stage(cfg: ApiBatchConfig, urls: List[str], info: Dict[str, Any],
                          fetch_cancelled: bool, *, log: LogCallback,
                          progress: ProgressCallback,
                          cancel_event: Optional[threading.Event],
                          on_record: RecordCallback,
                          on_fetch: Optional[Callable[[Dict[str, Any]], None]],
                          preview_dir: Optional[str],
                          started_total: float) -> Dict[str, Any]:
    """下载 urls 中的图片并提取水印，返回与 run_api_batch 一致的结果字典。

    Args:
        cfg: 已校验的批量配置（使用超时、并发、请求头与下载携带请求头设置）。
        urls: 待下载并提取水印的图片 URL 列表。
        info: 来源信息字典（接口分页信息，或 URL 文本来源信息）。
        fetch_cancelled: 获取 URL 阶段是否已取消。
        log: 日志回调。
        progress: 进度回调 ``(fraction, text)``。
        cancel_event: 取消事件。
        on_record: 每完成一张图片的回调。
        on_fetch: URL 列表准备完毕后的回调，参数为 info 加上 ``url_count``。
        preview_dir: 本地预览缓存目录；提供时生成缩略图并写入 ``preview_path``。
        started_total: 整个任务开始时的 ``time.perf_counter()`` 时间戳。

    Returns:
        结果字典：``urls``、``results``、``fetch``、``summary``、``cancelled``、``elapsed_ms``。
    """
    def emit_log(message: str) -> None:
        _emit_safely(log, message)

    def emit_progress(fraction: float, text: str) -> None:
        _emit_safely(progress, float(fraction), text)

    if on_fetch is not None:
        _emit_safely(on_fetch, dict(info, url_count=len(urls)))

    base_result: Dict[str, Any] = {
        "urls": urls,
        "results": [],
        "fetch": info,
        "summary": {
            "total": len(urls), "success": 0, "failed": 0, "cancelled": 0,
            "pages": int(info.get("pages_fetched", 0)),
            "extracted": 0,
        },
        "cancelled": fetch_cancelled,
        "elapsed_ms": 0,
    }
    if fetch_cancelled or not urls:
        base_result["elapsed_ms"] = int((time.perf_counter() - started_total) * 1000)
        return base_result

    download_headers = dict(cfg.headers or {}) if cfg.download_with_headers else {}
    total = len(urls)
    records: List[Dict[str, Any]] = []

    def handle_record(record: Dict[str, Any]) -> None:
        records.append(record)
        if on_record is not None:
            _emit_safely(on_record, record)

    workers = max(1, min(16, cfg.workers, total))
    next_index = 0  # 0-based
    pending: Dict[Any, int] = {}
    completed = 0

    with ThreadPoolExecutor(max_workers=workers, thread_name_prefix="qcore-api") as pool:
        def submit_next() -> None:
            nonlocal next_index
            if _is_cancelled(cancel_event) or next_index >= total:
                return
            idx = next_index
            next_index += 1
            fut = pool.submit(_process_one, idx + 1, urls[idx], cfg, download_headers,
                              cancel_event, preview_dir)
            pending[fut] = idx

        for _ in range(workers):
            submit_next()

        while pending:
            done, _ = wait(list(pending.keys()), return_when=FIRST_COMPLETED)
            for fut in done:
                idx = pending.pop(fut)
                try:
                    record = fut.result()
                except Exception as exc:  # noqa: BLE001
                    record = {
                        "index": idx + 1, "url": urls[idx], "status": "失败",
                        "text": "", "algorithm": None, "algorithm_name": "", "extended": False,
                        "confidence": 0.0, "frame_bits": 0, "block_count": 0, "width": 0,
                        "height": 0, "size_bytes": 0, "elapsed_ms": 0,
                        "error": f"处理失败：{getattr(exc, 'message', exc)}",
                        "preview_path": "",
                        "download_path": "",
                    }
                handle_record(record)
                completed += 1
                ok = sum(1 for r in records if r.get("status") == "成功")
                emit_progress(completed / total,
                              f"提取水印 {completed}/{total}（成功 {ok}）")
                if not _is_cancelled(cancel_event):
                    submit_next()

    records.sort(key=lambda r: int(r.get("index", 0)))
    cancelled = bool(fetch_cancelled or _is_cancelled(cancel_event))
    success = sum(1 for r in records if r.get("status") == "成功")
    failed = sum(1 for r in records if r.get("status") == "失败")
    cancelled_count = sum(1 for r in records if r.get("status") == "已取消")
    summary = {
        "total": total,
        "success": success,
        "failed": failed,
        "cancelled": cancelled_count,
        "pages": int(info.get("pages_fetched", 0)),
        "extracted": len(records),
    }
    elapsed_ms = int((time.perf_counter() - started_total) * 1000)
    label = "URL 文本批量提取完成" if info.get("source") == "url_text" else "接口批量提取完成"
    emit_log(f"{label}：{len(records)}/{total} 张，成功 {success}，失败 {failed}，"
             f"耗时 {elapsed_ms} ms")
    return {
        "urls": urls,
        "results": records,
        "fetch": info,
        "summary": summary,
        "cancelled": cancelled,
        "elapsed_ms": elapsed_ms,
    }


def run_url_batch(urls_or_text: Any, *, workers: int = 4, timeout: float = 15.0,
                  headers: Any = "", download_with_headers: bool = False,
                  max_images: int = 0,
                  log: LogCallback = None, progress: ProgressCallback = None,
                  cancel_event: Optional[threading.Event] = None,
                  on_record: RecordCallback = None,
                  on_fetch: Optional[Callable[[Dict[str, Any]], None]] = None,
                  preview_dir: Optional[str] = None) -> Dict[str, Any]:
    """直接从 URL 文本批量下载图片并提取水印（不请求接口分页）。

    Args:
        urls_or_text: 任意文本、URL 列表或单个 URL 字符串；文本中的 http/https 链接会被自动识别并去重。
        workers: 下载并提取图片的并发线程数（1..16）。
        timeout: 单张图片下载超时秒数。
        headers: 图片下载请求头文本（``Key: Value`` 每行一个）或字典；仅当 ``download_with_headers`` 为真时生效。
        download_with_headers: 下载图片时是否携带 ``headers``。
        max_images: 最多处理多少张图片，0 表示不限制。
        log: 日志回调。
        progress: 进度回调 ``(fraction, text)``。
        cancel_event: 取消事件。
        on_record: 每完成一张图片的回调（在后台线程中依次调用）。
        on_fetch: URL 解析完成后的回调，参数包含 ``source = "url_text"`` 与 ``url_count``。
        preview_dir: 可选的本地预览缓存目录；提供时为每张图片生成缩略图并写入 ``preview_path``。

    Returns:
        结果字典：``urls``、``results``、``fetch``、``summary``、``cancelled``、``elapsed_ms``。
    """
    started_total = time.perf_counter()
    urls = parse_url_text(urls_or_text)
    cfg = _validate_config(ApiBatchConfig(
        url_template="https://url-text.invalid/",
        headers=headers,
        timeout=timeout,
        workers=workers,
        max_images=max(0, int(max_images or 0)),
        download_with_headers=bool(download_with_headers),
    ))
    if cfg.max_images > 0:
        urls = urls[:cfg.max_images]
    info: Dict[str, Any] = {
        "source": "url_text",
        "pages_fetched": 0,
        "url_count": len(urls),
        "stop_reason": "url_text",
        "warnings": [],
        "truncated": False,
    }
    return _run_extraction_stage(
        cfg, urls, info, False,
        log=log, progress=progress, cancel_event=cancel_event,
        on_record=on_record, on_fetch=on_fetch,
        preview_dir=preview_dir, started_total=started_total,
    )


def run_api_batch(config: ApiBatchConfig, log: LogCallback = None,
                  progress: ProgressCallback = None,
                  cancel_event: Optional[threading.Event] = None,
                  on_record: RecordCallback = None,
                  on_fetch: Optional[Callable[[Dict[str, Any]], None]] = None,
                  preview_dir: Optional[str] = None) -> Dict[str, Any]:
    """完整执行“请求接口 → 解析所有分页 URL → 下载图片 → 提取水印”。

    Args:
        config: 接口批量提取配置。
        log: 日志回调。
        progress: 进度回调 ``(fraction, text)``。
        cancel_event: 取消事件。
        on_record: 每完成一张图片的回调（在后台线程中依次调用）。
        on_fetch: 所有分页请求完成、得到 URL 列表后的回调，参数为分页信息字典。
        preview_dir: 可选的本地预览缓存目录；提供时会为每张已下载图片生成缩略图并写入
            结果记录的 ``preview_path``，供界面选中记录时展示对应图片。

    Returns:
        结果字典：``urls``、``results``、``fetch``（分页信息）、``summary``、``cancelled``、``elapsed_ms``。
    """
    cfg = _validate_config(config)
    started_total = time.perf_counter()
    fetch = fetch_all_image_urls(cfg, log=log, progress=progress, cancel_event=cancel_event)
    urls: List[str] = list(fetch.get("urls") or [])
    info = dict(fetch.get("info") or {})
    info.setdefault("source", "api")
    fetch_cancelled = bool(fetch.get("cancelled"))
    return _run_extraction_stage(
        cfg, urls, info, fetch_cancelled,
        log=log, progress=progress, cancel_event=cancel_event,
        on_record=on_record, on_fetch=on_fetch,
        preview_dir=preview_dir, started_total=started_total,
    )
