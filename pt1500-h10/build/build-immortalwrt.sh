#!/usr/bin/env bash
# Youhua PT1500-H10 (RTL9617C 2.5G) ImmortalWrt 一键可复现编译脚本
# 适用环境：Debian 12 / Ubuntu 22.04+（非 root 用户执行，建议 >=4 核 / 4GB RAM / 40GB 磁盘）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${WORK_DIR:-$HOME/build}"
REPO_URL="${REPO_URL:-https://github.com/crysister/rtl9617c-immortalwrt.git}"
REPO_BRANCH="${REPO_BRANCH:-master}"
JOBS="${JOBS:-$(nproc)}"

if [ "$(id -u)" -eq 0 ]; then
  echo "请勿直接使用 root 编译 ImmortalWrt；先以 root 执行 --install-deps，再切换到普通用户运行本脚本。" >&2
  if [ "${1:-}" != "--install-deps" ]; then
    exit 1
  fi
fi

if [ "${1:-}" = "--install-deps" ]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y \
    build-essential clang lld llvm flex bison g++ gawk gettext git \
    libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget \
    curl ca-certificates cpio xz-utils zstd time bc \
    libelf-dev libdw-dev libgmp-dev libmpc-dev libmpfr-dev pkg-config python3-dev \
    python3-pyelftools u-boot-tools device-tree-compiler jq
  echo "宿主依赖（含 clang/lld/llvm）安装完成。请切换到普通用户重新执行本脚本。"
  exit 0
fi

# 1. 安装 Rustup + aarch64-unknown-linux-musl（rtl9617c-pon-control 编译必需）
if ! command -v cargo >/dev/null 2>&1 && [ ! -x "$HOME/.cargo/bin/cargo" ]; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --profile minimal
fi
export PATH="$HOME/.cargo/bin:$PATH"
rustup target add aarch64-unknown-linux-musl

# 2. 检查 clang / ld.lld / llvm-objcopy（rtl9617c-pe-offload 裸机微码编译必需）
for bin in clang ld.lld llvm-objcopy llvm-objdump; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "缺少宿主工具: $bin，请先以 root 运行: sudo $0 --install-deps" >&2
    exit 1
  fi
done

# 3. 克隆源码并更新 feeds
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"
if [ ! -d rtl9617c-immortalwrt/.git ]; then
  git clone --depth=1 --single-branch -b "$REPO_BRANCH" "$REPO_URL" rtl9617c-immortalwrt
fi
cd rtl9617c-immortalwrt
./scripts/feeds update -a
./scripts/feeds install -a

# 4. 载入 PT1500-H10 最小配置并解析依赖
cp "$SCRIPT_DIR/pt1500-h10.config" .config
make defconfig

# 5. 下载源码包并编译
make download -j8
make -j"$JOBS"

echo "=== 编译完成，输出文件如下 ==="
ls -lh bin/targets/rtl9617c/generic/
cat bin/targets/rtl9617c/generic/sha256sums
