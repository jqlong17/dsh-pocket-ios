# 入口端口：自动回落 + 持久化 + 失败可见

- 日期：2026-11-24
- 预估工时：**120 分钟**（spec 15 / 端口模块与测试 30 / 接线 25 / 面板 20 / 双机验证 30）
- 状态：**已完成**

## 背景

插件存在一个固定入口端口（默认 3091），用于 tailscale serve / cloudflared / 局域网二维码。
它的存在是必要的：DSH web 自己的端口**每次重启都变**（Mac 上从 50128 → 58588 → 51470…），
隧道与二维码需要一个跨重启稳定的锚点。

但旧实现有三个问题：

1. **拿到端口的方式有多个副本**：`PROXY_PORT` 常量、`ensureTailscaleServe(port = 3091)` 的默认参数、
   调用处写死的 `ensureTailscaleServe(3091)`。设了 `DSH_POCKET_IOS_PROXY_PORT` 也不生效。
2. **端口被占用时只打一条 warn**，代理根本不监听：面板显示「二维码不可用」，用户无从判断。
3. **失败不可见**：没有把「为什么不可用」传到界面。

## 目标（UX 原则）

1. **零配置**：用户永远不需要填端口。默认 3091，被占用自动换，换了记住。
2. **恒定**：端口跨重启稳定（持久化），`tailscale serve` 的持久配置才不会指向空端口；
   用户不该因为内部换端口而重新扫码（局域网地址真的变了除外）。
3. **失败可操作**：一个原因 + 一个下一步，不弹窗、不打断。
4. **进阶可选**：`DSH_POCKET_IOS_PROXY_PORT` 保留给命令行用户，面板不放输入框。

## 实现

### 端口选取（`lib/proxy-port.js`，纯逻辑可单测）

- `portCandidates(start, maxTries)`：从起点连续给出候选。
- `selectProxyPort({ candidates, isFree, ephemeral })`：第一个空闲者胜出；全占则交系统分配（0）。
- `readPersistedPort` / `writePersistedPort`：`~/.dsh/dsh-pocket-ios/proxy-port`。
- `preferredPort({ envPort, persistedPort, defaultPort })`：**环境变量 > 上次成功的端口 > 默认 3091**。

### 接线（`lib/index.js`）

- `DEFAULT_PROXY_PORT = 3091`（仅默认值）、`ENV_PROXY_PORT`、运行期 `proxyPort`、`proxyPortFallback`。
- 启动时：读持久化 → `preferredPort` → 逐个探测 → `server.listen(proxyPort)` →
  若发生回落，记录 `proxyPortFallback = { from, to }` 并写日志与持久化。
- 所有地址生成（局域网、EasyTier、二维码、serve、cloudflared、overview）统一读 `proxyPort`。
- `ensureTailscaleServe(port)` **去掉默认参数**：漏传立刻暴露，而不是悄悄回落到 3091。

### 可见性

- `tailscale.status` 与 `overview.self` 都返回 `portFallback` 与 `port`。
- 面板在「固定地址」上方显示：`端口 3091 被占用，已自动改用 3092`（仅回落时出现）。

## 场景与期望体验

| 场景 | 用户看到 | 用户要做 |
| --- | --- | --- |
| 正常 | 二维码可用 | 扫码 |
| 3091 被占（Tailscale） | 一切照常（地址是域名，端口不可见） | 无 |
| 3091 被占（局域网） | 二维码端口自动变 3092 + 一行提示 | 扫新码 |
| 3091 被占（Cloudflare） | 隧道指向新端口 | 扫新码（域名本来就会变） |
| 两台 DSH 同机 | 第二台回落并提示 | 知道怎么回事 |

## 测试计划

- `plugin/test/proxy-port.test.js`（target: node --test）：
  候选生成、首选空闲、首选被占回落、全占交系统、环境变量优先、持久化优先、持久化读写与非法值。
- 真机演练（阿里云）：停服务 → 占住 3091 → 启动 → 应绑 3092 且持久化 3092、日志有回落记录 →
  清理后重启 → 回到 3091。

## 结果

- `npm test` 68 通过 0 失败（含新增 9 条端口用例）。
- 阿里云演练：占住 3091 后启动，节点实际监听 **3092**，`proxy-port` 写入 3092，
  日志出现 `入口端口 3091 被占用，已自动改用 3092`；清理后重启回到 3091。
- Mac 与阿里云均已部署；`tailscale serve` 指向实际端口。

## 偏差与后续

- 未做「回落时主动刷新 tailscale serve」：目前依赖下一次 `tailscale.status`/`pair` 调用刷新
  （面板一打开就会触发）。若用户完全不打开面板且依赖上一次 serve 配置，Tailscale 模式会短暂指向旧端口。
- 未在 UI 暴露端口设置（按原则 4 刻意不做）。
- App 侧「主机名为主、端口为次」的展示调整另开改动。

## 参考实现

- `lib/proxy-port.js` / `test/proxy-port.test.js`
- `lib/index.js`（proxyPort 定义、listen IIFE、modeStatus/overview 返回）
- `plugin/client/client.js`（固定地址上方的回落提示）
