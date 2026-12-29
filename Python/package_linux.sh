#!/usr/bin/env bash
# 构建 Linux（glibc 发行版）独立应用（自带 Python + PySide6 运行环境）。
# 默认使用 conda-forge glibc 2.17 基线运行时，可兼容 Ubuntu/Debian/CentOS/RHEL/Fedora/Arch/openSUSE 等；
# 支持在 Linux 原生构建，也支持在 macOS/Windows 上交叉组装，无需 Docker。
# 同时生成 Debian/Ubuntu .deb、Fedora/RHEL/openSUSE .rpm、Arch .pkg.tar.zst 原生安装包（--no-installers 可关闭）。
# 用法：bash package_linux.sh [--arch auto|all|x64|arm64|x64,arm64] [--no-archive] [--no-installers] [--cross-only] [--native]
# 需要 Alpine 等 musl 发行版或 armv7/ppc64le/riscv64/s390x/loongarch64 架构请使用 package_linux_musl.sh。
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
exec "$PY" packaging/package.py "$@" --target linux
