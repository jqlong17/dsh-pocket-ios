# 1.4 启停 DSH：用脚本，不要手工 kill，也不要保活

启停是高频操作（改插件、换连接方式、端口冲突）。手工做容易踩三个坑：只 kill 不启动、
起了没等端口、忘了 serve 还指向旧端口。

```bash
./scripts/dsh-ctl.sh start          # 启动（已在运行则不动）
./scripts/dsh-ctl.sh stop           # 彻底关闭：SIGTERM → 12s 后 SIGKILL，永不弹框
./scripts/dsh-ctl.sh restart        # 关闭并重新启动（等到进程与插件端口真的起来）
./scripts/dsh-ctl.sh status         # 进程 / 端口 / 版本 / 最近记录
./scripts/dsh-ctl.sh log 30         # 看生命周期日志

./scripts/restart-dsh.sh [延迟秒数|--check]   # 旧入口，已收敛为 dsh-ctl 的薄壳
```

- **单一真源**：`scripts/dsh-ctl.sh`
- **桌面入口**：`~/Desktop/DSH工具箱/{启动,重启,关闭}DSH.command`（薄包装）
- 日志：`~/.dsh/logs/dsh.log`，只记状态变化，一行一个事件：
  `START` / `STOP` / `INTERRUPT` / `START-FAIL` / `STOP-FAIL`。
  `INTERRUPT` 是**下次启动时补记**的异常结束（崩溃/被杀/断电），并带 `crashlog=<n>:<文件名>`
  指向 `~/Library/Logs/DeepSeek Harness/crash-*.log`。

**不做保活（2026-11-30 用户明确要求，别再加）**：不装 launchd/cron、没有定时探测、
没有「挂了自动拉起」、没有延时自启。历史教训两个：

1. `launchctl submit` 提交的作业会被 launchd 当常驻任务，脚本退出就再跑一遍 ——
   实测退化成每 10 秒一次 `open -a`（runs 600+），窗口反复抢前台。
2. 旧 watchdog 用 `pgrep -f "…MacOS/DeepSeek Harness"` 找端口，而 macOS 上这个模式
   **匹配不到 Electron 主进程**（只匹配 Helper），于是永远找不到端口、把正常运行判成挂了。
   现在一律用 `ps -Ao pid=,command=` + 精确到行尾的匹配（见 `main_pid()`）。

