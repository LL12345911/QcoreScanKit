#!/usr/bin/env bash
# 一键在任意一个平台生成 macOS、Windows、Linux 三套自带运行环境的独立应用。
# 本机平台使用 PyInstaller 原生构建，其余平台通过 micromamba 下载目标平台运行时交叉组装。
# 用法：bash package_all.sh [--arch x64|arm64] [--no-archive] [--cross-only]
set -euo pipefail
cd "$(dirname "$0")"
PY="${PACKAGE_PYTHON:-}"
if [[ -z "$PY" ]]; then
  for c in python3.12 python3.13 python3.11 python3.10 python3 python; do
    if command -v "$c" >/dev/null 2>&1; then PY="$c"; break; fi
  done
fi
if [[ -z "$PY" ]]; then echo "未找到 Python 3（3.10–3.14）" >&2; exit 1; fi
exec "$PY" packaging/package.py "$@" --target all
