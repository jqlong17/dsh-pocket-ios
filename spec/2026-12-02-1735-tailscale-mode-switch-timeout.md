# 切换 Tailscale 无反应：mode.set 被 serve 拖到超时

> **Status**：Accepted（2026-12-02 17:31 用户反馈「插件里切换 Tailscale 没有变化」）
> **起始日期**：2026-12-02
> **对应提交**：见本次提交
> **对应问题**：面板点 Tailscale，单选按钮和地址都不变；`~/.dsh/dsh-pocket-ios/mode.json` 却已是 tailscale

## 证据

插件日志（`~/.dsh/dsh-pocket-ios/tailscale.log`）：

```
09:30:39.939  mode.set saved tailscale +3ms
09:30:39.939  mode -> tailscale
09:30:55.963  mode.set serve ok=false url= +16027ms
09:30:55.964  mode.set about to respond +16028ms
```

`tailscale serve` 单次 CLI 超时 8 秒，`ensureTailscaleServe` 还会轮询确认，总共 16 秒；
面板 RPC 先超时 → 界面不更新。模式已保存，所以磁盘上是 tailscale。

同日日志里还有大量「serve 核对失败（不影响出码）」「serve 指向已纠正」——
`tailscaleStatus()` 每次状态查询都核对 serve，CLI 故障时把每 2 秒一次的轮询也拖慢。

## 改法

1. `mode.set` 切到 tailscale 时**不再同步等 serve**：先回 `state: 'starting'`（同 cloudflare 的异步约定），
   serve 在后台补，完成后写 `tailscale.json`；前端 `fastPoll` 会在 1–3 秒内拿到真实地址。
2. `tailscaleStatus()` 的 serve 核对**节流 60 秒**：CLI 故障时不再让每次状态查询等 8 秒。
3. 客户端 `setMode` 的 `catch` 里补一次 `refreshStatus()`：请求超时但模式已保存时，按钮和地址也能跟上。

## 测试

- `plugin` 单测 193 条全绿；`node --check` 通过。
- 真机验证需重启 DSH 让插件重新加载（`./scripts/restart-dsh.sh`），再切一次 Tailscale：
  预期按钮立即切到 Tailscale，1–3 秒内出现 `https://<机器>.<tailnet>.ts.net` 地址。
