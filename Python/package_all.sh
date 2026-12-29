#!/usr/bin/env bash
# 一键在任意一个平台生成 macOS、Windows、Linux 三套自带运行环境的独立应用。
# 本机平台使用 PyInstaller 原生构建，其余平台通过 micromamba 下载目标平台运行时交叉组装。
# 用法：bash package_all.sh [--arch auto|all|x64|arm64|x64,arm64] [--no-archive] [--cross-only]
# 示例：bash package_all.sh --arch all 将一次生成 macOS/Windows/Linux 各自的 x64 与 arm64 共六套产物。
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
exec "$PY" packaging/package.py "$@" --target all
