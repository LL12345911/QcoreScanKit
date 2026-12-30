#!/usr/bin/env bash
# 一键在任意一个平台生成 macOS、Windows、Linux（glibc + Alpine musl）自带运行环境的独立应用。
# macOS/Windows 本机且架构匹配时使用 PyInstaller 原生构建；Linux glibc 默认使用可移植 conda 运行时交叉组装；
# Alpine/musl 通过官方 APK 静态组装（不依赖 Docker）。需要单平台可分别运行 package_linux.sh / package_linux_musl.sh。
# 用法：bash package_all.sh [--target ...] [--arch auto|all|x64|arm64|...] [--no-archive] [--cross-only]
# 示例：bash package_all.sh --arch all 将生成 macOS x64/arm64/arm64e.x1、Windows/Linux glibc x64+arm64 以及 Linux musl 七种架构产物（arm64e.x1 需 macOS 27 + Xcode 27）。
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
