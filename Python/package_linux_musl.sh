#!/usr/bin/env bash
# 构建 Alpine Linux（musl）独立应用（自带 Python + PySide6 运行环境）。
# 直接下载 Alpine 官方 APK 并静态组装，无需 Docker / root / apt；支持七种 CPU 架构：
# x64、arm64、armv7、ppc64le、riscv64、s390x、loongarch64。
# 同时生成 Alpine .apk 原生安装包（--no-installers 可关闭）。
# 用法：bash package_linux_musl.sh [--arch auto|all|x64|arm64|armv7|ppc64le|riscv64|s390x|loongarch64|...] [--no-archive] [--no-installers]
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
exec "$PY" packaging/package.py "$@" --target linux-musl
