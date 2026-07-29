#!/usr/bin/env bash
set -euo pipefail

# LiangliangSVN 重启脚本。
# 重启逻辑拆分调用 stop/start，保证 PID 校验、健康检查和日志提示保持一致。

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
"$ROOT_DIR/stop.sh"
"$ROOT_DIR/start.sh"
