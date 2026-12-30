#!/usr/bin/env bash
# 构建 macOS 独立应用（自带 Python + PySide6 运行环境）。
# 可在 macOS 上原生构建（PyInstaller），也可在 Windows/Linux 上交叉组装 .app。
# 用法：bash package_macos.sh [--arch auto|all|x64|arm64|arm64e.x1|x64,arm64,...] [--no-archive] [--cross-only]
set -euo pipefail
cd "$(dirname "$0")"
PY="${PACKAGE_PYTHON:-}"
if [[ -z "$PY" && -x ".venv/bin/python" ]]; then
  PY=".venv/bin/python"
fi
if [[ -z "$PY" ]]; then
  for c in python3.12; do
    if command -v "$c" >/dev/null 2>&1; then PY="$c"; break; fi
  done
fi
if [[ -z "$PY" ]]; then echo "未找到 Python 3.12，请先安装或通过 PACKAGE_PYTHON 指定" >&2; exit 1; fi
exec "$PY" packaging/package.py "$@" --target macos
