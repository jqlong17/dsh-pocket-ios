#!/bin/bash
#
# restart-dsh.sh — 重启本机 DeepSeek Harness（DSH），并等它真的起来。
#
# 为什么单独成脚本：重启 DSH 是高频操作（改插件、加载新代码、换连接方式）。
# 手工做容易踩三个坑：
#   1) 只 kill 不启动 → 面板/插件全掉线
#   2) 起了但没等端口 → 立刻扫码/请求会失败
#   3) 只重启 App，忘了 Tailscale serve 还指着旧端口
#
# 用法：
#   ./scripts/restart-dsh.sh            # 立即重启
#   ./scripts/restart-dsh.sh 20         # 延迟 20 秒（先关会话再重启）
#   ./scripts/restart-dsh.sh --check    # 只检查环境，不重启
#
# 退出码：0 成功（或 --check 通过）；1 启动失败；2 用法错误。

set -u

APP_NAME="DeepSeek Harness"
APP_PATH="/Applications/${APP_NAME}.app"
WAIT_SECONDS="${1:-0}"
LOG_DIR="${HOME}/.dsh/logs"
LOG_FILE="${LOG_DIR}/restart-dsh.log"

usage() {
  echo "用法：$0 [延迟秒数|--check]" >&2
  exit 2
}

log() {
  mkdir -p "$LOG_DIR"
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"
}

# 当前插件监听端口（DeepSeek 进程的 TCP LISTEN，排除回环 GUI 端口）
plugin_port() {
  lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null \
    | awk '$1 ~ /^DeepSeek/ && $9 ~ /\*:[0-9]+$/ { sub(/^\*:/, "", $9); print $9 }' \
    | sort -n | tail -1
}

dsh_pid() {
  # 进程路径可能是 /Applications/... 也可能在 AppTranslocation 下（从 dmg/下载目录启动），
  # 所以只匹配 App 包内的可执行文件相对路径，不锚定前缀。
  # 用 ps+awk 而不是 pgrep -f：macOS 的 pgrep -f 对含空格/斜杠的长模式不可靠（实测匹配不到）。
  ps -Ao pid,command 2>/dev/null \
    | awk '/DeepSeek Harness.app\/Contents\/MacOS\/DeepSeek Harness/ && !/awk/ { print $1; exit }'
}

check_env() {
  local ok=0
  if [ -d "$APP_PATH" ]; then
    echo "  ✅ App：$APP_PATH"
  else
    echo "  ❌ 找不到 $APP_PATH"; ok=1
  fi
  local pid; pid="$(dsh_pid)"
  if [ -n "$pid" ]; then echo "  ✅ 运行中：pid $pid"; else echo "  ⚠️  当前没在运行"; fi
  local port; port="$(plugin_port)"
  if [ -n "$port" ]; then echo "  ✅ 插件端口：$port"; else echo "  ⚠️  没看到插件端口"; fi
  local serve_ok=0
  if [ -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]; then
    local serve
    serve="$(/Applications/Tailscale.app/Contents/MacOS/Tailscale serve status 2>/dev/null | head -3)"
    if printf '%s' "$serve" | grep -q 'proxy'; then
      echo "  ✅ Tailscale serve 有映射"; serve_ok=1
    else
      echo "  ⚠️  Tailscale serve 没有映射（重启后插件会自动对齐）"
    fi
  fi
  echo "  日志：$LOG_FILE"
  return "$ok"
}

case "$WAIT_SECONDS" in
  --check|-c)
    echo "== DSH 环境检查 =="
    check_env
    exit $?
    ;;
  ''|*[!0-9]*)
    usage
    ;;
esac

echo "== 重启 DSH（延迟 ${WAIT_SECONDS}s）=="
log "restart requested delay=${WAIT_SECONDS}s old_pid=$(dsh_pid) old_port=$(plugin_port)"

if [ "$WAIT_SECONDS" -gt 0 ]; then
  echo "  ${WAIT_SECONDS}s 后开始…"
  sleep "$WAIT_SECONDS"
fi

# 1) 优雅退出（走 AppleScript，让 Electron 有机会落盘）
if pgrep -f "DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness" >/dev/null 2>&1; then
  echo "  → 退出现有实例"
  osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    [ -n "$(dsh_pid)" ] || break
    sleep 0.5
  done
  # 还没退就强制收掉（避免僵尸进程占着端口）
  if [ -n "$(dsh_pid)" ]; then
    echo "  → 优雅退出超时，强制结束"
    pkill -f "DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness" 2>/dev/null || true
    sleep 1
  fi
fi

# 2) 启动
echo "  → 启动 $APP_NAME"
open -a "$APP_PATH" || { log "open failed"; echo "  ❌ 启动失败"; exit 1; }

# 3) 等它真的起来（最长 60 秒）
echo "  → 等待启动完成"
NEW_PID=""
for _ in $(seq 1 120); do
  NEW_PID="$(dsh_pid)"
  [ -n "$NEW_PID" ] && break
  sleep 0.5
done
if [ -z "$NEW_PID" ]; then
  log "start failed: no process"
  echo "  ❌ 60 秒内没起来，看 $LOG_DIR 下的启动日志"
  exit 1
fi

NEW_PORT=""
for _ in $(seq 1 120); do
  NEW_PORT="$(plugin_port)"
  [ -n "$NEW_PORT" ] && break
  sleep 0.5
done

log "restart done new_pid=${NEW_PID} new_port=${NEW_PORT:-none}"
echo "  ✅ 已重启：pid ${NEW_PID}，插件端口 ${NEW_PORT:-（暂未监听，稍等几秒）}"
echo "  下一步：手机重新扫码（如果端口或地址变了）；日志 $LOG_FILE"
