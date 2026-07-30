#!/usr/bin/env bash
set -euo pipefail

# LiangliangSVN Linux 编译脚本。
# 目标：源码包解压后，在已安装 FPC 的 Linux 环境中完成本机工具链检查和编译。
# 全新服务器可显式传入 --install-deps，由脚本安装 GNU 链接器、CRT 和 SQLite 依赖。

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$ROOT_DIR/backend/src"
BUILD_DIR="$ROOT_DIR/build/units"
BIN_DIR="$ROOT_DIR/bin"
BIN="$BIN_DIR/liangliangsvn"
CLEAN_BUILD=0
INSTALL_DEPS=0
FPC_LIBRARY_ARGS=()

info() {
  echo "[build] $*"
}

warn() {
  echo "[build] WARN: $*" >&2
}

die() {
  echo "[build] ERROR: $*" >&2
  exit 1
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    die "未找到命令：$1。请先安装后再执行本脚本。"
  fi
}

usage() {
  cat <<'EOF'
用法：bash build.sh [--clean] [--install-deps]

  --clean         清理旧编译输出后重新编译。
  --install-deps  使用当前发行版包管理器安装本机链接工具链和 SQLite 依赖，然后编译。
  -h, --help      显示本帮助。
EOF
}

run_privileged() {
  # 软件包安装必须显式使用 --install-deps；非 root 环境只通过 sudo 提权当前命令。
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "安装编译依赖需要 root 权限；当前用户不是 root，且系统未安装 sudo。"
  fi
}

install_build_dependencies() {
  # FPC 在 Linux 链接阶段仍需要 GNU ld、glibc CRT 对象和 GCC 运行时对象。
  # 这里只安装本机链接与运行依赖；FPC 编译器本身仍由发行版或管理员安装。
  if command -v apt-get >/dev/null 2>&1; then
    info "检测到 apt，安装 Debian/Ubuntu 编译依赖..."
    run_privileged apt-get update
    run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      build-essential binutils libc6-dev libsqlite3-dev sqlite3 curl ca-certificates apache2-utils
  elif command -v dnf >/dev/null 2>&1; then
    info "检测到 dnf，安装 RHEL/Rocky/Alma 编译依赖..."
    run_privileged dnf install -y \
      gcc binutils glibc-devel sqlite-devel sqlite curl ca-certificates httpd-tools
  elif command -v yum >/dev/null 2>&1; then
    info "检测到 yum，安装 RHEL/CentOS 编译依赖..."
    run_privileged yum install -y \
      gcc binutils glibc-devel sqlite-devel sqlite curl ca-certificates httpd-tools
  elif command -v zypper >/dev/null 2>&1; then
    info "检测到 zypper，安装 openSUSE/SLES 编译依赖..."
    run_privileged zypper --non-interactive install \
      gcc binutils glibc-devel sqlite3-devel sqlite3 curl ca-certificates apache2-utils
  else
    die "未识别 apt-get、dnf、yum 或 zypper，请按发行版手工安装 GCC、binutils、glibc 开发包和 SQLite 开发包。"
  fi
}

print_dependency_hint() {
  cat >&2 <<'EOF'
[build] Debian 12 / Ubuntu 修复命令（root 执行，普通用户请在前面加 sudo）：
  apt-get update
  apt-get install -y build-essential binutils libc6-dev libsqlite3-dev sqlite3 curl ca-certificates apache2-utils

[build] 也可以让本脚本识别发行版并安装依赖后继续编译：
  bash build.sh --install-deps
EOF
}

add_fpc_library_dir() {
  local candidate="$1"
  local existing

  # 同一个多架构目录只传一次，避免 FPC 命令行出现重复的 -Fl 参数。
  for existing in "${FPC_LIBRARY_ARGS[@]}"; do
    if [ "$existing" = "-Fl$candidate" ]; then
      return
    fi
  done
  FPC_LIBRARY_ARGS+=("-Fl$candidate")
}

check_native_linker_toolchain() {
  local missing=()
  local object_name object_path sqlite_path linker_arg

  # ppcx64 可以完成 Pascal 编译，但最终 ELF 链接仍依赖系统 ld 和 GCC 提供的 CRT 对象。
  if ! command -v ld >/dev/null 2>&1; then
    missing+=("ld（binutils）")
  fi
  if ! command -v gcc >/dev/null 2>&1; then
    missing+=("gcc（GCC 工具链）")
  else
    for object_name in crti.o crtbegin.o crtend.o crtn.o; do
      object_path="$(gcc -print-file-name="$object_name" 2>/dev/null || true)"
      if [ -z "$object_path" ] || [ "$object_path" = "$object_name" ] || [ ! -f "$object_path" ]; then
        missing+=("$object_name")
      else
        # 手工安装的 FPC 配置可能没有当前 GCC 版本目录，显式传给最终链接器更可靠。
        add_fpc_library_dir "$(dirname "$object_path")"
      fi
    done

    # FPC 的 sqlite3conn 最终需要可供链接器解析的 libsqlite3.so 开发链接文件。
    sqlite_path="$(gcc -print-file-name=libsqlite3.so 2>/dev/null || true)"
    if [ -z "$sqlite_path" ] || [ "$sqlite_path" = "libsqlite3.so" ] || [ ! -f "$sqlite_path" ]; then
      missing+=("libsqlite3.so（SQLite 开发包）")
    else
      add_fpc_library_dir "$(dirname "$sqlite_path")"
    fi
  fi

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "[build] ERROR: Linux 本机链接工具链不完整，缺少：${missing[*]}" >&2
    print_dependency_hint
    exit 1
  fi

  info "本机链接器: $(command -v ld)"
  info "GCC: $(command -v gcc)"
  for linker_arg in "${FPC_LIBRARY_ARGS[@]}"; do
    info "FPC 链接搜索目录: ${linker_arg#-Fl}"
  done
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --clean)
      CLEAN_BUILD=1
      ;;
    --install-deps)
      INSTALL_DEPS=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "未知参数：$1"
      ;;
  esac
  shift
done

if [ "$INSTALL_DEPS" -eq 1 ]; then
  install_build_dependencies
fi

if [ "$CLEAN_BUILD" -eq 1 ]; then
  # 只清理本项目编译输出目录，不触碰 data/logs/conf 等运行期和配置文件。
  info "清理旧编译输出..."
  rm -rf "$BUILD_DIR" "$BIN"
fi

mkdir -p "$BUILD_DIR" "$BIN_DIR"

info "检查 FPC..."
require_command fpc
fpc -iV

info "检查 Linux 本机链接工具链..."
check_native_linker_toolchain

# sqlite3 命令不是编译硬依赖，但生产排障会经常使用；这里给出友好提醒。
if ! command -v sqlite3 >/dev/null 2>&1; then
  warn "未找到 sqlite3 命令。服务仍可能编译成功，但建议安装 sqlite3 便于数据库检查。"
fi

info "编译 LiangliangSVN 服务端..."
fpc \
  -Mobjfpc \
  -Sh \
  "${FPC_LIBRARY_ARGS[@]}" \
  -Fu"$SRC_DIR" \
  -FU"$BUILD_DIR" \
  -FE"$BIN_DIR" \
  -o"$BIN" \
  "$SRC_DIR/liangliangsvn.lpr"

if [ ! -f "$BIN" ]; then
  die "编译结束但未生成可执行文件：$BIN"
fi

chmod +x "$BIN"
info "完成: $BIN"
info "可执行：bash start.sh"
