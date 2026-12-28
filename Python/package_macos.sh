#!/usr/bin/env bash
# 仅在 macOS 上打包 QcoreScanKit 水印工具为独立 .app（自带 Python 环境）。
# 用法：bash package_macos.sh [--no-archive] [--python /path/to/python3.12]
set -euo pipefail
cd "$(dirname "$0")"

HOST_SYSTEM="$(uname -s)"
if [[ "$HOST_SYSTEM" != "Darwin" ]]; then
  echo "错误：package_macos.sh 只能在 macOS 上运行（当前系统：$HOST_SYSTEM）。" >&2
  echo "PyInstaller 不支持交叉编译，macOS 产物无法在其它系统上生成。" >&2
  exit 2
fi

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  python3 packaging/package.py --help
  exit 0
fi

PY=""
if [[ -n "${PACKAGE_PYTHON:-}" ]]; then
  PY="$PACKAGE_PYTHON"
else
  for candidate in python3.12 python3.13 python3.11 python3.10 python3.14 python3 \
                   "$HOME/.local/bin/python3.12" /opt/homebrew/bin/python3 /usr/bin/python3; do
    if command -v "$candidate" >/dev/null 2>&1 || [[ -x "$candidate" ]]; then
      if "$candidate" -c "import tkinter" >/dev/null 2>&1; then
        PY="$candidate"
        break
      fi
    fi
  done
fi
if [[ -z "$PY" ]]; then
  echo "未找到带 tkinter 的 Python 3，请先安装 Python 或设置 PACKAGE_PYTHON。" >&2
  exit 1
fi

exec "$PY" packaging/package.py "$@" --target macos
