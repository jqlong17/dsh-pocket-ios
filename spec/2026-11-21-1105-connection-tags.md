# 连接标签：给每条消息记下它到达时的真实连接

- 日期：2026-11-21 11:05
- 预估工时：45 分钟
- 状态：实现中

## 背景 / 问题

用户希望「每次对话都带上来路的标签」，而不是让我每次去 `lsof`、查遥测、看 Tailscale 状态推断。
现在这些信息散在三个地方，而且**没有任何一处和具体消息绑定**：

| 信息 | 现在在哪 | 问题 |
| --- | --- | --- |
| App 的网络类型 / 探测结果 | `app-telemetry-*.jsonl`（每 10 秒一条） | 只有时间戳，不指向具体消息 |
| 消息来源（手机/电脑） | 消息正文末尾的 `U+2063 ×2` | 只能区分设备，不含网络 |
| 实际链路（局域网/Tailscale） | `lsof`、`tailscale status` | 事后查、只能看当前，看不到历史 |

**结果**：用户问「我刚才那条是怎么连进来的」，我只能靠时间戳猜。

## 目标

1. **每条 iOS 发来的消息**，都记一条「它到达时的连接快照」
2. **按 `rpcId` 关联**，能和会话文件里的事件逐条对上
3. **零风险**：不改 App、不改 DSH、不动消息内容

非目标（下一步再说）：
- **不进对话上下文**（方案 C，用 `agent/pre-step` 注入；要先验证第三方插件的 API 可用性）
- **不显示在 App 界面上**

## 方案

### 一、内存里的「当前连接快照」

**数据源**：已有的 `/telemetry`（App 每 10 秒上报，**免认证、已在工作**）。

从 payload 里提取：

```
network  ← payload.probeNetwork（wifi / cellular / other）
path     ← payload.probes 里 isCurrent=true 那条的地址（局域网 / Tailscale）
rttMs    ← 同一条的 rttMs
reachable← 同一条的 ok
```

**放在内存**（`latestConnection`），带时间戳。**超过 60 秒没有新 telemetry 就视为未知**——
App 锁屏/退后台后状态会过期，不能拿旧值去标新消息。

### 二、扫会话文件时补标签

**复用 `push-watch` 已有的 10 秒扫描**（`listActiveSessionFiles` + `readTailEvents`），
额外做一件事：

1. 从尾部事件里找出所有 `user/message` 且 `source.kind === 'user'`
2. 取它的 `rpcId`（和 `seq`、`time`）
3. **`rpcId` 没记过** → 写一行到 `connection-tags.jsonl`

### 三、标签文件

`~/.dsh/dsh-pocket-ios/connection-tags.jsonl`，一行一条：

```json
{"recordedAt":"2026-11-21T11:10:00+08:00","rpcId":"7a697289…",
 "sessionId":"session-76527050…","messageAt":1795225800000,
 "ios":true,"network":"cellular","path":"https://ruska…ts.net",
 "rttMs":12,"reachable":true}
```

**`ios` 一列**：正文末尾带 `U+2063 ×2` → true。**这一列让「设备来源」和「网络路径」并列可查。**

**去重**：内存里保留最近 200 个已记录的 `rpcId`（不读全文件，避免每次都解析）。

## 影响面

| 文件 | 变更 |
| --- | --- |
| `plugin/lib/connection-tags.js` | **新增**：快照提取 + 标签生成（纯函数） |
| `plugin/test/connection-tags.test.js` | **新增** |
| `plugin/lib/index.js` | telemetry 更新快照；扫描循环里补标签 |

**不动**：App、DSH 核心、消息内容、现有遥测格式。

## 测试计划

**Node（`cd plugin && node --test test/connection-tags.test.js`）**

1. `testExtractsNetworkAndPath`：从遥测 payload 提取 network / path / rtt
2. `testNoCurrentProbeYieldsUnknown`：探测里没有 `isCurrent` 时标记 unknown（不瞎猜）
3. `testStaleSnapshotExpires`：超过 60 秒的旧快照不用于标新消息
4. `testDetectsIOSMarker`：正文末尾 `U+2063 ×2` → `ios: true`
5. `testDecodesTailscalePath`：Tailscale 地址归类为 `tailscale`，内网 IP 归类为 `lan`
6. `testTagDedupesByRpcId`：同一个 rpcId 只记一次
7. `testTagShape`：输出字段齐全、不含凭证

**端到端**

8. 真机发一条消息 → `connection-tags.jsonl` 出现对应行，`network`/`path` 与实际一致

## 参考实现

- `plugin/lib/push-scan.js`：同样的「纯判定 + 可单测」写法
- `plugin/lib/index.js` 的 `noteVisibleSession`：已有「telemetry 更新内存状态」的先例
- `dsh-net-record.py` 的 `probe_session`：从会话文件取 `rpcId` 的做法

## 风险

| 风险 | 处理 |
| --- | --- |
| **App 锁屏后 telemetry 停，快照过期** | 60 秒 TTL；过期标 `unknown` 而不是沿用旧值 |
| **扫尾部漏掉很早的消息** | 只记「最近 30 分钟活跃会话」的消息，历史不补（补也没意义） |
| **标签文件无限增长** | 每行很小；超过 1 万行按天切分（后续再加，先观察） |
| **rpcId 重复** | 内存去重（最近 200 个） |

## 预估依据

| 项 | 分钟 |
| --- | --- |
| spec | 8 |
| `connection-tags.js` + 7 条测试 | 20 |
| 接线到 telemetry + 扫描循环 | 12 |
| 真机验证 | 5 |
| **合计** | **45** |
