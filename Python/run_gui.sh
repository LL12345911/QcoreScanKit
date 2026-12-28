#!/usr/bin/env bash
# 启动 QcoreScanKit 图片水印工具（PySide6 图形界面）。
# 使用 Python/.venv 统一虚拟环境，支持直接透传 GUI 参数，例如：
#   ./run_gui.sh --tab generate
#   ./run_gui.sh --theme dark --tab extract
# 也可通过 PACKAGE_PYTHON 指定其他 Python 3.12 解释器。
set -euo pipefail
cd "$(dirname "$0")"

PY="${PACKAGE_PYTHON:-}"
if [[ -z "$PY" ]]; then
  if [[ -x ".venv/bin/python" ]]; then
    PY=".venv/bin/python"
  else
    echo "未找到统一虚拟环境 .venv/bin/python。" >&2
    echo "请先在 Python 目录执行：" >&2
    echo "  python3.12 -m venv .venv" >&2
    echo "  .venv/bin/python -m pip install -e . -r packaging/requirements-build.txt" >&2
    exit 1
  fi
fi

if [[ ! -x "$PY" ]]; then
  echo "指定的 Python 不可执行：$PY" >&2
  exit 1
fi

exec "$PY" -m qcore_watermark.gui "$@"