#!/bin/bash
#
# restart-dsh.sh — 兼容壳（2026-11-30 起）。
#
# 真逻辑统一到 scripts/dsh-ctl.sh，本文件只保留旧入口，避免文档/肌肉记忆失效：
#   ./scripts/restart-dsh.sh            → dsh-ctl.sh restart
#   ./scripts/restart-dsh.sh 20         → 等 20 秒再 restart
#   ./scripts/restart-dsh.sh --check    → dsh-ctl.sh status
#
# 历史（别再走回去）：本脚本曾用 `launchctl submit` 拉起 DSH。launchd 会把提交的作业
# 当成需要常驻的任务，脚本退出就再跑一遍 —— 实测变成每 10 秒执行一次 `open -a`
# （runs 涨到 600+），表现为窗口反复抢前台、DSH 反复自启。
# 现在不装 launchd、不做保活、不做延时自启；要关就关，要起就一次起。

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CTL="$HERE/dsh-ctl.sh"

if [ ! -x "$CTL" ]; then
  echo "❌ 找不到 $CTL"
  exit 1
fi

case "${1:-}" in
  --check|-c) exec "$CTL" status ;;
  ''|0)       exec "$CTL" restart ;;
  *[!0-9]*)   echo "用法: $(basename "$0") [延迟秒数|--check]"; exit 2 ;;
  *)          echo "等 ${1}s 后重启…"; sleep "${1}"; exec "$CTL" restart ;;
esac
