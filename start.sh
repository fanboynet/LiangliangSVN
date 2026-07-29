#!/usr/bin/env bash
set -euo pipefail

# LiangliangSVN 启动脚本。
# 默认以源码包根目录作为工作目录，确保 conf/app.ini 中的相对路径稳定生效。

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$ROOT_DIR/bin/liangliangsvn"
CONF="${LLSVN_CONF:-$ROOT_DIR/conf/app.ini}"
RUN_DIR="$ROOT_DIR/run"
LOG_DIR="$ROOT_DIR/logs"
PID_FILE="$RUN_DIR/liangliangsvn.pid"
LOG_FILE="$LOG_DIR/server.out"
CREDENTIAL_FILE="$RUN_DIR/initial-admin.txt"
START_TIMEOUT="${LLSVN_START_TIMEOUT:-15}"

info() {
  echo "[start] $*"
}

warn() {
  echo "[start] WARN: $*" >&2
}

die() {
  echo "[start] ERROR: $*" >&2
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
  # 保护 PID 文件被复用的场景，避免把其他进程误认为 LiangliangSVN。
  local pid="$1"
  local exe_path
  if [ -r "/proc/$pid/exe" ]; then
    exe_path="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"
    [ "$exe_path" = "$BIN" ] || [ "$exe_path" = "$BIN (deleted)" ]
    return
  fi
  ps -p "$pid" -o args= 2>/dev/null | grep -F "$BIN" >/dev/null 2>&1
}

read_ini_value() {
  # 读取简单 key=value 配置；当前 app.ini 没有复杂转义，足够用于脚本健康检查。
  local section="$1"
  local key="$2"
  awk -F= -v section="[$section]" -v key="$key" '
    $0 == section { in_section=1; next }
    /^\[/ { in_section=0 }
    in_section {
      name=$1
      gsub(/^[ \t]+|[ \t]+$/, "", name)
    }
    in_section && name == key {
      value=$0
      sub(/^[^=]*=/, "", value)
      gsub(/^[ \t]+|[ \t]+$/, "", value)
      print value
      exit
    }
  ' "$CONF"
}

health_url() {
  local port
  port="$(read_ini_value server port)"
  if [ -z "$port" ]; then
    port="8080"
  fi
  echo "http://127.0.0.1:$port/api/health"
}

show_initial_admin() {
  # 首次密码只在当前启动终端显示一次，随后立即删除临时文件，避免进入长期日志。
  if [ ! -f "$CREDENTIAL_FILE" ]; then
    return
  fi
  chmod 600 "$CREDENTIAL_FILE" 2>/dev/null || true
  echo
  echo "============================================================"
  cat "$CREDENTIAL_FILE"
  echo "============================================================"
  echo
  rm -f "$CREDENTIAL_FILE"
}

mkdir -p "$RUN_DIR" "$LOG_DIR"

if [ ! -x "$BIN" ]; then
  die "未找到可执行文件：$BIN。请先执行 bash build.sh。"
fi

if [ ! -f "$CONF" ]; then
  die "未找到配置文件：$CONF"
fi

if ! is_integer "$START_TIMEOUT"; then
  die "LLSVN_START_TIMEOUT 必须是秒数。"
fi

if [ -f "$PID_FILE" ]; then
  OLD_PID="$(cat "$PID_FILE")"
  if process_exists "$OLD_PID"; then
    if pid_matches_binary "$OLD_PID"; then
      info "服务已运行，PID=$OLD_PID"
      show_initial_admin
      exit 0
    fi
    warn "PID 文件中的进程不是当前服务，清理旧 PID 文件：$OLD_PID"
  fi
  rm -f "$PID_FILE"
fi

show_initial_admin
cd "$ROOT_DIR"
rm -f "$CREDENTIAL_FILE"
LLSVN_BOOTSTRAP_CREDENTIAL_FILE="$CREDENTIAL_FILE" \
  nohup "$BIN" -c "$CONF" >> "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"
PID="$(cat "$PID_FILE")"

for i in $(seq 1 "$START_TIMEOUT"); do
  if ! process_exists "$PID"; then
    rm -f "$PID_FILE"
    show_initial_admin
    warn "服务启动后立即退出，最近日志如下："
    tail -n 40 "$LOG_FILE" 2>/dev/null || true
    exit 1
  fi

  if command -v curl >/dev/null 2>&1; then
    if curl -fsS "$(health_url)" >/dev/null 2>&1; then
      info "LiangliangSVN 已启动，PID=$PID"
      info "健康检查：$(health_url)"
      info "日志文件：$LOG_FILE"
      show_initial_admin
      exit 0
    fi
  else
    # 没有 curl 时只能确认进程存活，实际 HTTP 状态可登录 Web UI 或查看日志确认。
    sleep 1
    info "LiangliangSVN 已启动，PID=$PID"
    info "未找到 curl，跳过 HTTP 健康检查。"
    info "日志文件：$LOG_FILE"
    show_initial_admin
    exit 0
  fi

  sleep 1
done

info "LiangliangSVN 已启动，PID=$PID"
warn "进程存活，但在 ${START_TIMEOUT}s 内未通过 HTTP 健康检查：$(health_url)"
info "日志文件：$LOG_FILE"
show_initial_admin
