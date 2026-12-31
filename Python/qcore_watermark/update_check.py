"""版本更新检查：通过 GitHub Releases 查询版本与更新内容。

优先使用 GitHub Releases API；未登录触发 403 限流时自动回退到
GitHub Releases Atom 订阅源（不占用 API 限额），并支持通过环境变量
QCORE_GITHUB_TOKEN / GITHUB_TOKEN 提供 Token 提升 API 限额。
"""

from __future__ import annotations

import html
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from html.parser import HTMLParser
from typing import Any, Callable, Optional

REPO_URL = "https://github.com/LL12345911/QcoreScanKit"
RELEASES_URL = f"{REPO_URL}/releases"
RELEASES_API = "https://api.github.com/repos/LL12345911/QcoreScanKit/releases"
LATEST_RELEASE_API = f"{RELEASES_API}/latest"
RELEASES_ATOM_URL = f"{REPO_URL}/releases.atom"
ATOM_NS = {"a": "http://www.w3.org/2005/Atom"}


class UpdateCheckError(Exception):
    """检查更新失败（网络、接口或响应格式异常）。"""


@dataclass(frozen=True)
class UpdateCheckResult:
    current_version: str
    latest_version: Optional[str] = None
    has_update: bool = False
    release_url: str = RELEASES_URL
    release_name: str = ""
    notes: str = ""
    error: Optional[str] = None


@dataclass(frozen=True)
class ReleaseInfo:
    """GitHub Release 条目（用于关于页同步历史版本更新内容）。"""

    version: str
    name: str = ""
    published_at: str = ""
    body: str = ""
    html_url: str = ""


def parse_version(text: str) -> tuple[int, ...]:
    """解析版本号中的数字段（忽略前导 v 与预发布后缀），如 v1.4.0 -> (1, 4, 0)。"""
    match = re.search(r"(\d+(?:\.\d+)*)", str(text or "").strip())
    if not match:
        raise ValueError(f"无法解析版本号：{text!r}")
    return tuple(int(part) for part in match.group(1).split("."))


def is_newer_version(latest: str, current: str) -> bool:
    left = parse_version(latest)
    right = parse_version(current)
    width = max(len(left), len(right))
    return left + (0,) * (width - len(left)) > right + (0,) * (width - len(right))


def _request_text(url: str, timeout: float, accept: str) -> str:
    headers = {"User-Agent": "QcoreToolkit-UpdateCheck", "Accept": accept}
    token = (os.environ.get("QCORE_GITHUB_TOKEN") or os.environ.get("GITHUB_TOKEN") or "").strip()
    if token and url.startswith("https://api.github.com/"):
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        remaining = ""
        try:
            remaining = str(exc.headers.get("X-RateLimit-Remaining") or "")
        except Exception:  # noqa: BLE001
            remaining = ""
        if exc.code == 403 and ("rate limit" in str(exc).lower() or remaining == "0"):
            raise UpdateCheckError("GitHub API 访问频率受限（未登录每小时约 60 次）") from exc
        raise UpdateCheckError(f"HTTP {exc.code}: {exc.reason}") from exc
    except Exception as exc:  # noqa: BLE001
        raise UpdateCheckError(str(exc)) from exc


def _default_fetch(api_url: str, timeout: float) -> Any:
    raw = _request_text(api_url, timeout, "application/vnd.github+json")
    try:
        return json.loads(raw)
    except Exception as exc:  # noqa: BLE001
        raise UpdateCheckError(f"响应不是有效 JSON：{exc}") from exc


def _default_fetch_text(url: str, timeout: float) -> str:
    return _request_text(url, timeout, "application/atom+xml, application/xml, text/xml, */*")


class _ReleaseHTMLToMarkdown(HTMLParser):
    """把 GitHub Releases Atom 中的 HTML 正文转为轻量 Markdown 文本。"""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.lines: list[str] = []
        self._buf: list[str] = []
        self._prefix = ""
        self._list_depth = 0

    def _flush(self) -> None:
        text = re.sub(r"\s+", " ", "".join(self._buf)).strip()
        self._buf.clear()
        if text:
            self.lines.append(f"{self._prefix}{text}")
        self._prefix = ""

    def handle_starttag(self, tag: str, attrs: list[tuple[str, Optional[str]]]) -> None:
        tag = tag.lower()
        if re.fullmatch(r"h[1-6]", tag):
            self._flush()
            self._prefix = "#" * int(tag[1]) + " "
        elif tag in ("ul", "ol"):
            self._flush()
            self._list_depth += 1
        elif tag == "li":
            self._flush()
            indent = "  " * max(0, self._list_depth - 1)
            self._prefix = f"{indent}- "
        elif tag == "br":
            self._flush()
        elif tag in ("p", "div", "blockquote", "table", "tr"):
            self._flush()

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        if re.fullmatch(r"h[1-6]", tag):
            self._flush()
        elif tag == "li":
            self._flush()
        elif tag in ("p", "div", "blockquote", "table", "tr", "ul", "ol"):
            self._flush()
            if tag in ("ul", "ol"):
                self._list_depth = max(0, self._list_depth - 1)

    def handle_data(self, data: str) -> None:
        if data:
            self._buf.append(data)

    def text(self) -> str:
        self._flush()
        return "\n".join(self.lines)


def _html_to_release_markdown(content: str) -> str:
    parser = _ReleaseHTMLToMarkdown()
    try:
        parser.feed(str(content or ""))
        parser.close()
    except Exception:  # noqa: BLE001
        plain = re.sub(r"<[^>]+>", " ", str(content or ""))
        return html.unescape(plain).strip()
    return parser.text()


def _parse_release_data(current_version: str, data: dict[str, Any]) -> UpdateCheckResult:
    tag = str(data.get("tag_name") or data.get("name") or "").strip()
    if not tag:
        return UpdateCheckResult(current_version=str(current_version), error="发布信息缺少版本号")
    try:
        has_update = is_newer_version(tag, str(current_version))
    except ValueError as exc:
        return UpdateCheckResult(current_version=str(current_version), error=f"版本号解析失败：{exc}")
    latest = tag.lstrip("vV")
    notes = str(data.get("body") or "").strip()
    return UpdateCheckResult(
        current_version=str(current_version),
        latest_version=latest,
        has_update=has_update,
        release_url=str(data.get("html_url") or RELEASES_URL),
        release_name=str(data.get("name") or tag),
        notes=notes[:2000],
    )


def check_for_updates(current_version: str, *, timeout: float = 8.0,
                       api_url: str = LATEST_RELEASE_API,
                       fetcher: Optional[Callable[[str, float], dict[str, Any]]] = None,
                       atom_text_fetcher: Optional[Callable[[str, float], str]] = None) -> UpdateCheckResult:
    """查询最新发布版本；API 限流时自动回退 Atom 源；失败返回带 error 的结果。"""
    fetch = fetcher or _default_fetch
    try:
        data = fetch(api_url, timeout)
    except Exception as exc:  # noqa: BLE001
        if fetcher is not None:
            return UpdateCheckResult(current_version=str(current_version), error=f"检查更新失败：{exc}")
        try:
            releases = _fetch_atom_releases(atom_text_fetcher or _default_fetch_text,
                                            RELEASES_ATOM_URL, timeout, max_pages=1)
        except Exception as atom_exc:  # noqa: BLE001
            return UpdateCheckResult(
                current_version=str(current_version),
                error=f"检查更新失败：{exc}；备用 Releases Atom 源也失败：{atom_exc}",
            )
        if not releases:
            return UpdateCheckResult(current_version=str(current_version),
                                     error=f"检查更新失败：{exc}；备用 Releases Atom 源没有可用版本")
        latest = releases[0]
        data = {
            "tag_name": latest.version,
            "name": latest.name or latest.version,
            "body": latest.body,
            "html_url": latest.html_url,
        }
    if not isinstance(data, dict):
        return UpdateCheckResult(current_version=str(current_version), error="检查更新失败：响应格式异常")
    return _parse_release_data(current_version, data)


def _fetch_api_releases(fetch: Callable[[str, float], Any], api_url: str, timeout: float,
                        per_page: int, max_pages: int) -> list[ReleaseInfo]:
    results: list[ReleaseInfo] = []
    seen: set[str] = set()
    for page in range(1, max_pages + 1):
        url = f"{api_url}?per_page={per_page}&page={page}"
        try:
            data = fetch(url, timeout)
        except Exception as exc:  # noqa: BLE001
            raise UpdateCheckError(str(exc)) from exc
        if isinstance(data, dict):
            message = str(data.get("message") or "").strip()
            if "rate limit" in message.lower():
                message = "GitHub API 访问频率受限（未登录每小时约 60 次）"
            raise UpdateCheckError(message or "响应格式异常")
        if not isinstance(data, list):
            raise UpdateCheckError("响应格式异常")
        if not data:
            break
        for raw in data:
            if not isinstance(raw, dict) or bool(raw.get("draft")):
                continue
            tag = str(raw.get("tag_name") or raw.get("name") or "").strip()
            if not tag:
                continue
            try:
                parse_version(tag)
            except ValueError:
                continue
            version = tag.lstrip("vV")
            if not version or version in seen:
                continue
            seen.add(version)
            published = str(raw.get("published_at") or raw.get("created_at") or "").strip()
            date_text = published[:10] if len(published) >= 10 else published
            results.append(ReleaseInfo(
                version=version,
                name=str(raw.get("name") or tag).strip(),
                published_at=date_text,
                body=str(raw.get("body") or "").strip(),
                html_url=str(raw.get("html_url") or f"{RELEASES_URL}/tag/{tag}").strip(),
            ))
        if len(data) < per_page:
            break
    results.sort(key=lambda item: parse_version(item.version), reverse=True)
    return results


def _version_from_atom_entry(title: str, href: str) -> str:
    match = re.search(r"/releases/tag/([^/?#]+)", href or "")
    candidates = [urllib.parse.unquote(match.group(1))] if match else []
    candidates.append(title)
    for candidate in candidates:
        value = str(candidate or "").strip()
        if not value:
            continue
        found = re.search(r"v?(\d+(?:\.\d+)+)", value)
        if found:
            return found.group(1)
    return ""


def _fetch_atom_releases(text_fetch: Callable[[str, float], str], atom_url: str,
                         timeout: float, max_pages: int = 10) -> list[ReleaseInfo]:
    results: list[ReleaseInfo] = []
    seen: set[str] = set()
    for page in range(1, max_pages + 1):
        url = atom_url if page == 1 else f"{atom_url}?page={page}"
        try:
            xml_text = text_fetch(url, timeout)
        except Exception as exc:  # noqa: BLE001
            raise UpdateCheckError(str(exc)) from exc
        try:
            root = ET.fromstring(xml_text)
        except Exception as exc:  # noqa: BLE001
            raise UpdateCheckError(f"Releases Atom 源解析失败：{exc}") from exc
        entries = root.findall("a:entry", ATOM_NS)
        if not entries:
            break
        for entry in entries:
            title = str(entry.findtext("a:title", default="", namespaces=ATOM_NS) or "").strip()
            link = entry.find("a:link", ATOM_NS)
            href = str(link.attrib.get("href") or "").strip() if link is not None else ""
            version = _version_from_atom_entry(title, href)
            if not version or version in seen:
                continue
            seen.add(version)
            updated = str(entry.findtext("a:updated", default="", namespaces=ATOM_NS)
                          or entry.findtext("a:published", default="", namespaces=ATOM_NS) or "").strip()
            content = str(entry.findtext("a:content", default="", namespaces=ATOM_NS) or "")
            if content.strip().lower() in ("", "no content."):
                body = ""
            else:
                body = _html_to_release_markdown(content)
            results.append(ReleaseInfo(
                version=version,
                name=title or version,
                published_at=updated[:10] if len(updated) >= 10 else updated,
                body=body.strip(),
                html_url=href or f"{RELEASES_URL}/tag/{version}",
            ))
        if len(entries) < 10:
            break
    results.sort(key=lambda item: parse_version(item.version), reverse=True)
    return results


def fetch_releases(*, timeout: float = 8.0, api_url: str = RELEASES_API,
                   atom_url: str = RELEASES_ATOM_URL,
                   fetcher: Optional[Callable[[str, float], Any]] = None,
                   text_fetcher: Optional[Callable[[str, float], str]] = None,
                   per_page: int = 100, max_pages: int = 10) -> list[ReleaseInfo]:
    """分页获取仓库全部公开 Releases，按版本号从新到旧排序；跳过草稿与无效条目。

    GitHub API 不可用（例如未登录触发 403 rate limit）时，自动回退到
    不占用 API 限额的 Releases Atom 订阅源。
    """
    per_page = max(1, min(100, int(per_page)))
    max_pages = max(1, int(max_pages))
    try:
        return _fetch_api_releases(fetcher or _default_fetch, api_url, timeout, per_page, max_pages)
    except UpdateCheckError as api_exc:
        # 测试或调用方显式注入 fetcher 但未提供 Atom 文本获取器时，不发起真实网络回退。
        if fetcher is not None and text_fetcher is None:
            raise
        try:
            releases = _fetch_atom_releases(
                text_fetcher or _default_fetch_text, atom_url, timeout, max_pages=max_pages)
        except UpdateCheckError as atom_exc:
            raise UpdateCheckError(f"{api_exc}；备用 Releases Atom 源也失败：{atom_exc}") from atom_exc
        if not releases:
            raise UpdateCheckError(f"{api_exc}；备用 Releases Atom 源没有可用版本")
        return releases
