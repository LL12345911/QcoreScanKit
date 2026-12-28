#!/usr/bin/env bash
# 构建 Linux 独立应用（自带 Python + PySide6 运行环境）。
# 支持在 Linux 原生构建，也支持在 macOS/Windows 上交叉组装，无需 Docker。
# 用法：bash package_linux.sh [--arch x64|arm64] [--no-archive] [--cross-only]
set -euo pipefail
cd "$(dirname "$0")"
PY="${PACKAGE_PYTHON:-}"
if [[ -z "$PY" ]]; then
  for c in python3.12 python3.13 python3.11 python3.10 python3 python; do
    if command -v "$c" >/dev/null 2>&1; then PY="$c"; break; fi
  done
fi
if [[ -z "$PY" ]]; then echo "未找到 Python 3（3.10–3.14）" >&2; exit 1; fi
exec "$PY" packaging/package.py "$@" --target linux
