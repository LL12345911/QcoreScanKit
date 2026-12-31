"""版本更新检查：通过 GitHub Releases API 查询最新版本并与当前版本比较。"""

from __future__ import annotations

import json
import re
import urllib.request
from dataclasses import dataclass
from typing import Any, Callable, Optional

REPO_URL = "https://github.com/LL12345911/QcoreScanKit"
RELEASES_URL = f"{REPO_URL}/releases"
LATEST_RELEASE_API = "https://api.github.com/repos/LL12345911/QcoreScanKit/releases/latest"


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


def _default_fetch(api_url: str, timeout: float) -> dict[str, Any]:
    request = urllib.request.Request(
        api_url,
        headers={"User-Agent": "QcoreToolkit-UpdateCheck", "Accept": "application/vnd.github+json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8")
    except Exception as exc:  # noqa: BLE001
        raise UpdateCheckError(str(exc)) from exc
    try:
        data = json.loads(raw)
    except Exception as exc:  # noqa: BLE001
        raise UpdateCheckError(f"响应不是有效 JSON：{exc}") from exc
    if not isinstance(data, dict):
        raise UpdateCheckError("响应格式异常")
    return data


def check_for_updates(current_version: str, *, timeout: float = 8.0,
                       api_url: str = LATEST_RELEASE_API,
                       fetcher: Optional[Callable[[str, float], dict[str, Any]]] = None) -> UpdateCheckResult:
    """查询最新发布版本；失败时返回带 error 的结果而不是抛异常。"""
    fetch = fetcher or _default_fetch
    try:
        data = fetch(api_url, timeout)
    except Exception as exc:  # noqa: BLE001
        return UpdateCheckResult(current_version=str(current_version), error=f"检查更新失败：{exc}")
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
