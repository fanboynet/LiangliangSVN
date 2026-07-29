#!/usr/bin/env bash
set -euo pipefail

# 从 Apache Subversion 官方源码构建安装 svnauthz。
# 默认安装当前官方推荐 LTS：Subversion 1.14.5。
# 可通过环境变量覆盖：
#   SUBVERSION_VERSION=1.14.5
#   SUBVERSION_PREFIX=/opt/subversion-1.14.5
#   INSTALL_DEPS=1
#   LINK_BIN=1

VERSION="${SUBVERSION_VERSION:-1.14.5}"
PREFIX="${SUBVERSION_PREFIX:-/opt/subversion-$VERSION}"
MIRROR="${APACHE_MIRROR:-https://dlcdn.apache.org/subversion}"
DIST="${APACHE_DIST:-https://downloads.apache.org/subversion}"
WORK_DIR="${SVNAUTHZ_BUILD_DIR:-/tmp/liangliangsvn-subversion-build}"
INSTALL_DEPS="${INSTALL_DEPS:-0}"
LINK_BIN="${LINK_BIN:-1}"
ARCHIVE="subversion-$VERSION.tar.gz"
URL="$MIRROR/$ARCHIVE"
SHA_URL="$DIST/$ARCHIVE.sha512"

info() {
  echo "[svnauthz] $*"
}

warn() {
  echo "[svnauthz] WARN: $*" >&2
}

die() {
  echo "[svnauthz] ERROR: $*" >&2
  exit 1
}

run_as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "需要 root 权限执行：$*"
  fi
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    die "未找到命令：$1"
  fi
}

install_deps_if_requested() {
  if [ "$INSTALL_DEPS" != "1" ]; then
    return
  fi

  if command -v apt-get >/dev/null 2>&1; then
    run_as_root apt-get update
    run_as_root apt-get install -y \
      build-essential ca-certificates curl pkg-config \
      libapr1-dev libaprutil1-dev libsqlite3-dev zlib1g-dev \
      liblz4-dev libutf8proc-dev
  elif command -v dnf >/dev/null 2>&1; then
    run_as_root dnf install -y \
      gcc make ca-certificates curl pkgconf-pkg-config \
      apr-devel apr-util-devel sqlite-devel zlib-devel \
      lz4-devel utf8proc-devel
  elif command -v yum >/dev/null 2>&1; then
    run_as_root yum install -y \
      gcc make ca-certificates curl pkgconfig \
      apr-devel apr-util-devel sqlite-devel zlib-devel
  else
    die "未识别包管理器，请手工安装 APR、APR-util、SQLite、zlib、lz4、utf8proc 和编译工具。"
  fi
}

download_official_source() {
  mkdir -p "$WORK_DIR"
  cd "$WORK_DIR"

  info "下载 Apache Subversion 官方源码：$URL"
  curl -fL -o "$ARCHIVE" "$URL"
  info "下载 Apache 主发布目录 SHA512：$SHA_URL"
  curl -fL -o "$ARCHIVE.sha512" "$SHA_URL"

  if command -v sha512sum >/dev/null 2>&1; then
    info "校验 SHA512..."
    # 官方 sha512 文件第一列是哈希值；这里改写成本地文件名格式供 sha512sum 使用。
    awk '{print $1 "  " archive}' archive="$ARCHIVE" "$ARCHIVE.sha512" > "$ARCHIVE.sha512.local"
    sha512sum -c "$ARCHIVE.sha512.local"
  else
    warn "未找到 sha512sum，已跳过校验。生产环境建议安装 coreutils 后重新执行。"
  fi
}

build_and_install() {
  cd "$WORK_DIR"
  rm -rf "subversion-$VERSION"
  tar -xzf "$ARCHIVE"
  cd "subversion-$VERSION"

  info "配置源码，安装目录：$PREFIX"
  ./configure \
    --prefix="$PREFIX" \
    --without-berkeley-db \
    --without-serf \
    --without-apxs \
    --disable-mod-activation

  info "编译 Subversion..."
  make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"

  info "安装到 $PREFIX..."
  run_as_root make install

  if [ ! -x "$PREFIX/bin/svnauthz" ]; then
    die "安装完成但未找到 $PREFIX/bin/svnauthz"
  fi

  if [ "$LINK_BIN" = "1" ]; then
    info "创建 /usr/local/bin/svnauthz 软链接..."
    run_as_root ln -sfn "$PREFIX/bin/svnauthz" /usr/local/bin/svnauthz
  fi

  info "版本信息："
  "$PREFIX/bin/svnauthz" --version
  info "app.ini 建议配置："
  echo "svnauthz_bin=$PREFIX/bin/svnauthz"
  echo "enable_authz_validate=1"
}

install_deps_if_requested
require_command curl
require_command tar
require_command make
download_official_source
build_and_install
