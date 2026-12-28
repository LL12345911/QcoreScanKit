#!/usr/bin/env bash
# 在 Linux 上打包 QcoreScanKit 水印工具为独立可执行目录（自带 Python 环境）。
# 用法：bash package_linux.sh [--no-archive] [--python /path/to/python3.12]
set -euo pipefail
cd "$(dirname "$0")"

PY=""
if [[ -n "${PACKAGE_PYTHON:-}" ]]; then
  PY="$PACKAGE_PYTHON"
else
  for candidate in python3.12 python3.13 python3.11 python3.10 python3.14 python3; do
    if command -v "$candidate" >/dev/null 2>&1; then
      if "$candidate" -c "import tkinter" >/dev/null 2>&1; then
        PY="$candidate"
        break
      fi
    fi
  done
fi
if [[ -z "$PY" ]]; then
  echo "未找到带 tkinter 的 Python 3。Debian/Ubuntu 可执行：sudo apt install python3 python3-venv python3-tk" >&2
  exit 1
fi

exec "$PY" packaging/package.py "$@"