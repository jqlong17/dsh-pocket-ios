#!/bin/bash
#
# 重启 DSH —— 薄包装。真源：scripts/dsh-ctl.sh
#
# 为什么单独留这个入口：历史脚本、桌面工具和 AI 都调它。
# 真正的启停逻辑（SIGKILL 不弹确认框、脱离当前进程重启）在 dsh-ctl.sh。
#
# 用法：
#   ./scripts/restart-dsh.sh            # 立即重启
#   ./scripts/restart-dsh.sh 20         # 延迟 20 秒
#   ./scripts/restart-dsh.sh --check    # 只看状态
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
CTL="$DIR/dsh-ctl.sh"
ARG="${1:-0}"

case "$ARG" in
  --check|-c) exec "$CTL" status ;;
  ''|0) ;;
  *[!0-9]*) echo "用法：$0 [延迟秒数|--check]" >&2; exit 2 ;;
  *) echo "== 重启 DSH（延迟 ${ARG}s）=="; sleep "$ARG" ;;
esac

exec "$CTL" restart
