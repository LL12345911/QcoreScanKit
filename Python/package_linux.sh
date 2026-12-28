#!/usr/bin/env bash
# 打包 QcoreScanKit 水印工具为 Linux 独立可执行目录（自带 Python 环境）。
# 用法：
#   Linux 主机：bash package_linux.sh [--no-archive] [--python /path/to/python3.12]
#   macOS 主机：安装并启动 Docker Desktop 后运行同一命令，脚本会自动在 Linux 容器内构建；
#               可用 QCORE_DOCKER_PLATFORM=linux/amd64 指定容器架构，
#               用 QCORE_LINUX_DOCKER_IMAGE 覆盖默认镜像（ubuntu:22.04）。
set -euo pipefail
cd "$(dirname "$0")"

HOST_SYSTEM="$(uname -s)"
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  python3 packaging/package.py --help
  exit 0
fi

if [[ "$HOST_SYSTEM" != "Linux" ]]; then
  if [[ "${QCORE_NO_DOCKER:-0}" == "1" ]]; then
    echo "错误：当前系统是 $HOST_SYSTEM，已设置 QCORE_NO_DOCKER=1，未使用 Docker，无法构建 Linux 产物。" >&2
    exit 2
  fi
  if ! command -v docker >/dev/null 2>&1; then
    echo "错误：package_linux.sh 只能生成 Linux 产物，不能在 $HOST_SYSTEM 上直接构建（PyInstaller 不支持交叉编译）。" >&2
    echo "可选方案：" >&2
    echo "  1. 安装并启动 Docker Desktop 后重新执行 bash package_linux.sh，脚本会自动在 Linux 容器内构建；" >&2
    echo "  2. 在 Linux 主机上执行 bash package_linux.sh；" >&2
    echo "  3. 推送仓库后在 GitHub Actions 手动运行 package-desktop 工作流，选择 linux。" >&2
    exit 2
  fi
  if ! docker info >/dev/null 2>&1; then
    echo "错误：已找到 docker 命令，但 Docker 服务未启动或当前用户无权限访问，请先启动 Docker Desktop。" >&2
    exit 2
  fi

  IMAGE="${QCORE_LINUX_DOCKER_IMAGE:-ubuntu:22.04}"
  PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  echo "[package_linux] 当前主机为 $HOST_SYSTEM，使用 Docker 镜像 $IMAGE 在 Linux 容器内构建..." >&2

  run_docker() {
    if [[ -n "${QCORE_DOCKER_PLATFORM:-}" ]]; then
      docker run --rm --platform "$QCORE_DOCKER_PLATFORM" "$@"
    else
      docker run --rm "$@"
    fi
  }

  run_docker \
    -v "$PROJECT_ROOT:/workspace" \
    -w /workspace/Python \
    -e HOST_UID="$(id -u)" \
    -e HOST_GID="$(id -g)" \
    "$IMAGE" \
    bash -c '
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends python3 python3-venv python3-tk ca-certificates >/dev/null
bash package_linux.sh "$@"
if [[ -n "${HOST_UID:-}" && -n "${HOST_GID:-}" ]]; then
  chown -R "${HOST_UID}:${HOST_GID}" .package-venv-linux dist/linux build/pyinstaller/linux 2>/dev/null || true
fi
' qcore-linux-build "$@"
  exit 0
fi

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

exec "$PY" packaging/package.py "$@" --target linux
