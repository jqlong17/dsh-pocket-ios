#!/bin/bash
#
# dsh-ctl.sh — DeepSeek Harness 启停（start / stop / restart / status / log）
#
# 边界（2026-11-30 明确要求，别再加回来）：
#   · 不做保活：不装 launchd、不装 cron、没有「每 N 秒看一眼」、没有「挂了自动拉起」。
#     脚本跑完就退出，进程树里不留任何常驻监听。
#   · 关闭不留弹窗：只对主进程发信号。不调 osascript（会弹「想控制 App」授权框），
#     也不走窗口关闭（会弹「确定要离开吗」，要人点）。SIGTERM 12 秒不退才 SIGKILL，
#     即使中途冒出框，也会被强杀带走，不需要手动点。
#   · 日志只记「状态变化」，一行一个事件，不记每次探测，避免日志被噪音淹没。
#
# 记录文件：~/.dsh/logs/dsh.log
#   START       启动成功            pid / port / ver
#   STOP        正常关闭            pid / uptime / port / sig / reason
#   INTERRUPT   上次没走到 STOP 就没了（崩溃 / 被杀 / 断电），下次启动时补记
#   START-FAIL  启动失败            reason
#   STOP-FAIL   关了但进程还在      pid / sig
#
# 每条 INTERRUPT 会带 crashlog=<n>:<最新崩溃报告名>，直接对上 ~/Library/Logs/DeepSeek Harness/。
#
# 真源：~/projects/10-products/dsh/dsh-pocket-ios/scripts/dsh-ctl.sh
# 桌面入口：~/Desktop/DSH工具箱/{启动DSH,重启DSH,关闭DSH}.command

set -u

APP_NAME="DeepSeek Harness"
APP_PATH="${DSH_APP_PATH:-/Applications/${APP_NAME}.app}"
LOG_DIR="${DSH_LOG_DIR:-$HOME/.dsh/logs}"
LOG="$LOG_DIR/dsh.log"
ERR="$LOG_DIR/start-stderr.log"
STATE="$LOG_DIR/.dsh-state"
CRASH_DIR="${DSH_CRASH_DIR:-$HOME/Library/Logs/DeepSeek Harness}"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

mkdir -p "$LOG_DIR" 2>/dev/null

# ---------- 基础 ----------
stamp() { date '+%Y-%m-%d %H:%M:%S'; }
now()   { date +%s; }

record() {  # record EVENT [k=v ...]
  local ev="$1"; shift
  local n=0
  [ -f "$LOG" ] && n=$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')
  if [ "${n:-0}" -gt 500 ]; then
    tail -n 250 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
  printf '%s  %-10s %s\n' "$(stamp)" "$ev" "$*" >> "$LOG"
}

human_dur() {  # 秒 → 4h20m / 29m46s
  local s="${1:-}"
  [ -z "$s" ] && { echo unknown; return; }
  [ "$s" -lt 0 ] && s=0
  local d=$(( s / 86400 )) h=$(( s % 86400 / 3600 )) m=$(( s % 3600 / 60 ))
  if   [ "$d" -gt 0 ]; then printf '%dd%02dh' "$d" "$h"
  elif [ "$h" -gt 0 ]; then printf '%dh%02dm' "$h" "$m"
  else printf '%dm%02ds' "$m" "$(( s % 60 ))"; fi
}

# ---------- 进程与端口 ----------
# 注意：不用 pgrep -f。实测 macOS 上它匹配不到 Electron 主进程（只匹配到 Helper），
# 早期 watchdog 就是因此把"正常运行"判成"挂了"。ps 能看到完整命令行，可靠。
main_pid() {
  ps -Ao pid=,command= 2>/dev/null \
    | awk '/\/MacOS\/DeepSeek Harness$/ { print $1; exit }'
}

any_dsh_pid() {  # 所有 DSH 进程（含 Helper），用于收尾
  ps -Ao pid=,command= 2>/dev/null \
    | awk '/\/MacOS\/DeepSeek Harness/ { print $1 }'
}

plugin_port() {
  lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null \
    | awk '$1 ~ /^DeepSeek/ && $9 ~ /\*:[0-9]+$/ { sub(/^\*:/, "", $9); print $9 }' \
    | sort -n | tail -1
}

app_ver() { defaults read "$APP_PATH/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null; }

# 进程启动时刻（epoch）：用于「不是用本脚本起的」也能量出真实存活时长
proc_start_epoch() {
  local l
  l=$(ps -o lstart= -p "${1:-}" 2>/dev/null | sed 's/ *$//')
  [ -n "$l" ] || return 1
  date -j -f '%a %b %d %T %Y' "$l" +%s 2>/dev/null
}

# ---------- 状态文件：存在 = 上次启动还没被 STOP 收过尾 ----------
st_get() { [ -f "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | head -1; }

st_write() {
  printf 'pid=%s\nstart=%s\nport=%s\nver=%s\n' "$1" "$2" "$3" "$4" > "$STATE"
}

# 已经在跑但不是本脚本起的 → 用进程真实启动时刻补状态，让 STOP 的 uptime 有意义
adopt_state() {
  [ "$(st_get pid)" = "${1:-}" ] && return 0
  local st
  st=$(proc_start_epoch "$1") || return 0
  st_write "$1" "$st" "${2:-}" "${3:-?}"
}

# ---------- 崩溃报告 ----------
new_crashes() {  # $1=epoch，列出比它新的 crash-*.log
  local since="${1:-0}" f m
  [ -d "$CRASH_DIR" ] || return 0
  for f in "$CRASH_DIR"/crash-*.log; do
    [ -f "$f" ] || continue
    m=$(stat -f %m "$f" 2>/dev/null) || continue
    [ "$m" -gt "$since" ] && printf '%s\n' "$f"
  done
}

crash_field() {  # $1=epoch → crashlog=none | crashlog=<n>:<最新文件名>
  local list n newest
  list=$(new_crashes "${1:-0}")
  [ -z "$list" ] && { echo "crashlog=none"; return; }
  n=$(printf '%s\n' "$list" | wc -l | tr -d ' ')
  newest=$(printf '%s\n' "$list" | tail -1)
  echo "crashlog=${n}:$(basename "$newest")"
}

# ---------- 是否从 DSH 自己内部调用 ----------
inside_dsh() {
  local pid=$$ cmd
  while [ "${pid:-0}" -gt 1 ]; do
    cmd=$(ps -o command= -p "$pid" 2>/dev/null)
    case "$cmd" in *"/MacOS/DeepSeek Harness"*) return 0 ;; esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -n "$pid" ] || return 1
  done
  return 1
}

# 脱离 DSH 的会话/进程组再干活：否则关 DSH 时会把脚本自己一起带走（2026-11-28 踩过）
spawn_worker() {
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'use POSIX qw(setsid); setsid(); exec @ARGV; exit 1;' "$SELF" "$1" >/dev/null 2>&1 &
  else
    nohup "$SELF" "$1" >/dev/null 2>&1 &
  fi
  sleep 0.3
}

# ---------- start ----------
do_start() {
  local pid port ver i prev_pid prev_start start_hm rc

  pid=$(main_pid)
  if [ -n "$pid" ]; then
    port=$(plugin_port); ver=$(app_ver)
    adopt_state "$pid" "$port" "$ver"
    printf 'DSH 已在运行：pid=%s 端口=%s 版本=%s\n' "$pid" "${port:-未监听}" "${ver:-?}"
    printf '（没动它；要重启用 restart）\n'
    return 0
  fi

  # 上次没走到 STOP → 补记一条中断（崩溃报告一起带上，便于对时间）
  prev_pid=$(st_get pid); prev_start=$(st_get start)
  if [ -n "$prev_pid" ]; then
    [ -n "$prev_start" ] && start_hm=$(date -r "$prev_start" '+%m-%d %H:%M') || start_hm=unknown
    record INTERRUPT "prev_pid=$prev_pid last_start=$start_hm $(crash_field "${prev_start:-0}")"
    rm -f "$STATE"
  fi

  printf '正在启动 %s …\n' "$APP_NAME"
  /usr/bin/open -a "$APP_PATH" 2>>"$ERR"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    record START-FAIL "reason=open_rc_${rc}"
    printf '❌ 启动失败（open 返回 %s），看 %s\n' "$rc" "$ERR"
    return 1
  fi

  for i in $(seq 1 60); do
    sleep 1
    pid=$(main_pid)
    [ -n "$pid" ] && break
  done
  if [ -z "$pid" ]; then
    record START-FAIL "reason=no_process_after_60s"
    printf '❌ 60 秒内没看到主进程，看 %s\n' "$LOG_DIR"
    return 1
  fi

  port=""
  for i in $(seq 1 60); do
    port=$(plugin_port)
    [ -n "$port" ] && break
    sleep 1
  done

  ver=$(app_ver)
  st_write "$pid" "$(now)" "${port:-}" "${ver:-?}"
  record START "pid=$pid port=${port:-none} ver=${ver:-?}"
  printf '✅ 已启动 pid=%s 端口=%s 版本=%s\n' "$pid" "${port:-未监听}" "${ver:-?}"
  [ -z "$port" ] && printf '   端口还没起来，插件要等几秒；用 status 再看\n'
  return 0
}

# ---------- stop ----------
do_stop() {
  local reason="${1:-user}" pid port start up sig i r rest
  local prev_pid prev_start start_hm

  pid=$(main_pid)
  if [ -z "$pid" ]; then
    printf 'DSH 没在运行。\n'
    prev_pid=$(st_get pid); prev_start=$(st_get start)
    if [ -n "$prev_pid" ]; then
      [ -n "$prev_start" ] && start_hm=$(date -r "$prev_start" '+%m-%d %H:%M') || start_hm=unknown
      record INTERRUPT "prev_pid=$prev_pid last_start=$start_hm $(crash_field "${prev_start:-0}")"
      rm -f "$STATE"
      printf '（顺带补记了一条 INTERRUPT：上次没正常关闭）\n'
    fi
    return 0
  fi

  port=$(plugin_port)
  adopt_state "$pid" "$port" "$(app_ver)"
  start=$(st_get start)
  printf '正在关闭 %s（pid=%s）…\n' "$APP_NAME" "$pid"
  printf '  只用信号，不弹框（SIGTERM，12 秒不退再 SIGKILL）\n'

  kill -TERM "$pid" 2>/dev/null
  sig=TERM
  for i in $(seq 1 24); do
    sleep 0.5
    kill -0 "$pid" 2>/dev/null || break
  done
  if kill -0 "$pid" 2>/dev/null; then
    sig=KILL
    printf '  12 秒没退，强制结束\n'
    kill -KILL "$pid" 2>/dev/null
    sleep 1
  fi

  # 收尾：主进程被强杀时可能留下 Helper
  rest=$(any_dsh_pid)
  if [ -n "$rest" ]; then
    for r in $rest; do kill -TERM "$r" 2>/dev/null; done
    sleep 0.5
    rest=$(any_dsh_pid)
    for r in $rest; do kill -KILL "$r" 2>/dev/null; done
  fi

  up=unknown
  [ -n "$start" ] && up=$(human_dur $(( $(now) - start )))
  record STOP "pid=$pid uptime=$up port=${port:-none} sig=$sig reason=$reason"
  rm -f "$STATE"

  if kill -0 "$pid" 2>/dev/null; then
    record STOP-FAIL "pid=$pid sig=$sig"
    printf '❌ 进程 %s 还在，需要人工看\n' "$pid"
    return 1
  fi
  printf '✅ 已关闭\n'
  return 0
}

# ---------- restart ----------
do_restart() {
  do_stop restart
  sleep 1
  do_start
}

# ---------- status ----------
do_status() {
  local pid port ver start
  echo "==== DSH 状态 ===="
  pid=$(main_pid)
  if [ -n "$pid" ]; then
    port=$(plugin_port); ver=$(app_ver); start=$(st_get start)
    [ -z "$start" ] && start=$(proc_start_epoch "$pid")
    printf '进程   : 在跑  pid=%s\n' "$pid"
    if [ -n "$start" ]; then
      printf '启动   : %s（已 %s）\n' "$(date -r "$start" '+%m-%d %H:%M:%S')" "$(human_dur $(( $(now) - start )))"
    else
      printf '启动   : 未知（这次不是用 dsh-ctl 起的）\n'
    fi
    printf '端口   : %s\n' "${port:-未监听}"
    printf '版本   : %s\n' "${ver:-?}"
    printf '关闭   : 只发信号，不弹框\n'
  else
    printf '进程   : 没在跑\n'
  fi
  printf '日志   : %s\n' "$LOG"

  if [ -f "$STATE" ] && [ -z "$pid" ]; then
    printf '提醒   : 上次启动没留下 STOP（pid=%s），下次 start 会补记 INTERRUPT\n' "$(st_get pid)"
  fi

  echo "---- 最近记录 ----"
  if [ -f "$LOG" ]; then tail -n 8 "$LOG"; else echo "（还没有记录）"; fi
}

usage() {
  cat <<'EOF'
用法：
  dsh-ctl.sh start      启动（已在运行则不动，不重启）
  dsh-ctl.sh stop       彻底关闭（只在必要时强杀，永不弹框）
  dsh-ctl.sh restart    关闭并重新启动
  dsh-ctl.sh status     进程 / 端口 / 版本 / 最近记录
  dsh-ctl.sh log [n]    看生命周期日志（默认 20 行）

不做保活：没有定时探测、没有自动拉起、不装 launchd。
EOF
}

op="${1:-status}"
case "$op" in
  start)   do_start ;;
  stop)
    if inside_dsh; then
      spawn_worker __stop
      printf '已交给后台关闭（脱离当前会话执行）。\n这个会话会断开；日志：%s\n' "$LOG"
    else
      do_stop user
    fi
    ;;
  __stop) do_stop user ;;
  restart)
    if inside_dsh; then
      spawn_worker __restart
      printf '已交给后台重启（脱离当前会话执行）。\n这个会话会断开，几秒后 DSH 会自己回来；日志：%s\n' "$LOG"
    else
      do_restart
    fi
    ;;
  __restart) do_restart ;;
  status)  do_status ;;
  log)     tail -n "${2:-20}" "$LOG" 2>/dev/null || echo "（还没有记录）" ;;
  -h|--help|help) usage ;;
  *) usage; exit 2 ;;
esac
