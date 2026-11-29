#!/bin/bash
#
# restart-dsh.sh — 重启本机 DeepSeek Harness（DSH），并等它真的起来。
#
# 为什么是脚本：重启是高频操作（改插件、加载新代码、换连接方式）。手工做容易踩：
#   1) 只 kill 不启动 → 面板/插件全掉线
#   2) 起了但没等端口 → 立刻扫码/请求会失败
#   3) 用 osascript 退出 → macOS 弹「Terminal 想控制 App」授权窗
#
# 用法：
#   ./scripts/restart-dsh.sh            # 立即重启
#   ./scripts/restart-dsh.sh 20         # 延迟 20 秒
#   ./scripts/restart-dsh.sh --check    # 只检查环境，不重启
#
# 退出码：0 成功（或 --check 通过）；1 启动失败；2 用法错误。

set -u

APP_NAME="DeepSeek Harness"
APP_PATH="/Applications/${APP_NAME}.app"
ARG="${1:-0}"
LOG_DIR="${HOME}/.dsh/logs"
LOG_FILE="${LOG_DIR}/restart-dsh.log"

log() {
  mkdir -p "$LOG_DIR" 2>/dev/null
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
}

# 主进程 pid（路径可能在 /Applications，也可能在 AppTranslocation 下；
# 用 ps+awk，因为 macOS 的 pgrep -f 对含空格/斜杠的长模式不可靠）
dsh_pid() {
  ps -Ao pid,command 2>/dev/null \
    | awk '/DeepSeek Harness.app\/Contents\/MacOS\/DeepSeek Harness/ && !/awk/ { print $1; exit }'
}

# 插件监听端口（排除回环 GUI 端口）
plugin_port() {
  lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null \
    | awk '$1 ~ /^DeepSeek/ && $9 ~ /\*:[0-9]+$/ { sub(/^\*:/, "", $9); print $9 }' \
    | sort -n | tail -1
}

check_env() {
  local rc=0
  if [ -d "$APP_PATH" ]; then echo "  ✅ App：$APP_PATH"; else echo "  ❌ 找不到 $APP_PATH"; rc=1; fi
  if xattr -l "$APP_PATH" 2>/dev/null | grep -q quarantine; then
    echo "  ⚠️  App 带 com.apple.quarantine：会从 AppTranslocation 临时路径运行（路径每次变、重启易丢）"
    echo "      修复：xattr -d com.apple.quarantine \"$APP_PATH\""
  else
    echo "  ✅ 无隔离属性（从 /Applications 直接运行）"
  fi
  local pid; pid="$(dsh_pid)"
  if [ -n "$pid" ]; then echo "  ✅ 运行中：pid $pid"; else echo "  ⚠️  当前没在运行"; fi
  local port; port="$(plugin_port)"
  if [ -n "$port" ]; then echo "  ✅ 插件端口：$port"; else echo "  ⚠️  没看到插件端口"; fi
  local ts="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  if [ -x "$ts" ]; then
    if "$ts" serve status 2>/dev/null | grep -q 'proxy'; then
      local target
      target="$("$ts" serve status 2>/dev/null | awk '/proxy/ { print $NF; exit }')"
      echo "  ✅ Tailscale serve → $target"
      if [ -n "$port" ] && ! printf '%s' "$target" | grep -q ":$port\$"; then
        echo "  ⚠️  serve 指向的端口与插件端口不一致（重启后插件会自己对齐）"
      fi
    else
      echo "  ⚠️  Tailscale serve 没有映射"
    fi
  fi
  echo "  日志：$LOG_FILE"
  return "$rc"
}

if [ "$ARG" = "--check" ] || [ "$ARG" = "-c" ]; then
  echo "== DSH 环境检查 =="
  check_env
  exit $?
fi

case "$ARG" in
  ''|*[!0-9]*) echo "用法：$0 [延迟秒数|--check]" >&2; exit 2 ;;
esac

echo "== 重启 DSH（延迟 ${ARG}s）=="
log "restart requested delay=${ARG}s old_pid=$(dsh_pid) old_port=$(plugin_port)"

if [ "$ARG" -gt 0 ]; then
  echo "  ${ARG}s 后开始…"
  sleep "$ARG"
fi

OLD_PID="$(dsh_pid)"
if [ -n "$OLD_PID" ]; then
  # SIGTERM：Electron 会走正常退出流程；不用 osascript（会弹授权窗）
  echo "  → 退出现有实例（SIGTERM）"
  kill -TERM "$OLD_PID" 2>/dev/null || true
  for _ in $(seq 1 40); do
    [ -n "$(dsh_pid)" ] || break
    sleep 0.5
  done
  if [ -n "$(dsh_pid)" ]; then
    echo "  → 20 秒内没退出，强制结束"
    kill -KILL "$(dsh_pid)" 2>/dev/null || true
    sleep 1
  fi
fi

echo "  → 启动 $APP_NAME"
# 关键：不能直接在本进程里 open。本脚本的祖先进程就是 DSH，
# DSH 一旦被 SIGTERM 收掉，脚本自己也被带走 —— 表现就是「关掉了但没起来」
# （2026-11-28 用户实测）。用 launchctl 提交一个独立作业去 open，脱离进程树。
LAUNCH_LABEL="com.ruska.dsh-relaunch"
launchctl remove "$LAUNCH_LABEL" >/dev/null 2>&1 || true
if ! launchctl submit -l "$LAUNCH_LABEL" -- /usr/bin/open -a "$APP_PATH" 2>>"$LOG_FILE"; then
  # launchctl submit 在部分系统上不可用：退回 nohup setsid 风格的后台 open
  ( nohup /usr/bin/open -a "$APP_PATH" >/dev/null 2>&1 & ) || { log "open failed"; echo "  ❌ 启动失败"; exit 1; }
fi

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

# 关键：把自己从 launchctl 里移除。否则 launchd 会把作业当成需要常驻的任务，
# 脚本一退出就再跑一遍 —— 表现就是「DSH 反复自己重启」（2026-11-30 用户实测）。
launchctl remove com.ruska.dsh-restart-once >/dev/null 2>&1 || true
launchctl remove com.ruska.dsh-relaunch >/dev/null 2>&1 || true

log "restart done new_pid=${NEW_PID} new_port=${NEW_PORT:-none}"
echo "  ✅ 已重启：pid ${NEW_PID}，插件端口 ${NEW_PORT:-（暂未监听，稍等几秒）}"
echo "  日志 $LOG_FILE"
