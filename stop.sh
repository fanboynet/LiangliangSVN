#!/usr/bin/env bash
set -euo pipefail

# LiangliangSVN 停止脚本。

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$ROOT_DIR/bin/liangliangsvn"
PID_FILE="$ROOT_DIR/run/liangliangsvn.pid"
STOP_TIMEOUT="${LLSVN_STOP_TIMEOUT:-20}"

info() {
  echo "[stop] $*"
}

warn() {
  echo "[stop] WARN: $*" >&2
}

die() {
  echo "[stop] ERROR: $*" >&2
  exit 1
}

is_integer() {
  case "${1:-}" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

process_exists() {
  [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null
}

pid_matches_binary() {
  # 停止前确认 PID 确实属于当前源码包的服务，避免误杀 PID 复用后的其他进程。
  local pid="$1"
  local exe_path
  if [ -r "/proc/$pid/exe" ]; then
    exe_path="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"
    [ "$exe_path" = "$BIN" ] || [ "$exe_path" = "$BIN (deleted)" ]
    return
  fi
  ps -p "$pid" -o args= 2>/dev/null | grep -F "$BIN" >/dev/null 2>&1
}

if ! is_integer "$STOP_TIMEOUT"; then
  die "LLSVN_STOP_TIMEOUT 必须是秒数。"
fi

if [ ! -f "$PID_FILE" ]; then
  info "PID 文件不存在，服务可能未运行。"
  exit 0
fi

PID="$(cat "$PID_FILE")"
if [ -z "$PID" ] || ! process_exists "$PID"; then
  info "进程不存在，清理 PID 文件。"
  rm -f "$PID_FILE"
  exit 0
fi

if ! pid_matches_binary "$PID"; then
  warn "PID=$PID 不是当前 LiangliangSVN 可执行文件，清理 PID 文件但不杀进程。"
  rm -f "$PID_FILE"
  exit 0
fi

kill "$PID"
for i in $(seq 1 "$STOP_TIMEOUT"); do
  if ! process_exists "$PID"; then
    rm -f "$PID_FILE"
    info "服务已停止。"
    exit 0
  fi
  sleep 1
done

warn "普通停止超时，执行强制停止。"
kill -9 "$PID" 2>/dev/null || true
rm -f "$PID_FILE"
info "服务已强制停止。"
