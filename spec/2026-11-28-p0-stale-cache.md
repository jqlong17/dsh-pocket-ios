# P0：缓存状态不与环境核对 —— 二维码指向已失效域名（同类问题清查与防回归）

> **Status**：In Review
> **起始日期**：2026-11-28
> **预估工时**：240–320 分钟（P1 修复 90 / P2 客户端错误分类 70 / P3 清单门禁 80）
> **对应提交**：`17a35fc`（插件自纠正，已合）

## 背景 / 问题

**事故（2026-11-28，真实用户=开发者本人）：**

```
Mac 重装/迁移 Tailscale 后设备名变化：ruskamacbook-pro-1 → ruskamacbook-pro
插件仍按 ~/.dsh/dsh-pocket-ios/tailscale.json 的缓存出二维码
二维码里的 https://ruskamacbook-pro-1.tail619842.ts.net 已不存在
手机扫码 → 「未连接」，且没有任何可理解的提示
```

**证据：**

- `tailscale status` 显示本机为 `ruskamacbook-pro`（100.122.177.95）；旧名 `-1` 已不在 tailnet。
- 插件缓存文件 `tailscale.json: {"url":"https://ruskamacbook-pro-1.tail619842.ts.net"}`。
- 插件 `tailscaleStatus()` 在**有缓存时完全不校验**（原实现 `if (configuredUrl) { httpsUrl = configuredUrl }`）。
- App 侧：连接失败统一显示「未连接」，无法区分 DNS 失败 / TLS 失败 / 401 / 超时。

**为什么测试没抓到（这次要修的根因）：**

单测与 preflight 只覆盖「函数对该是对的输入返回对的结果」，**没有一个测试问过「缓存还成立吗」**。
缓存类缺陷的共同形态是：**代码路径完全正确，只是它的前提已经变了**。

## 目标与非目标

**目标（可验证）**

1. 所有**持久化/缓存状态**在对外暴露前都有一次**与环境核对（reconcile）**，且核对逻辑有单测。
2. 核对发现不一致时：**以真实环境为准、回写缓存、写一条日志**（不静默）。
3. App 端连接失败**错误分类**：DNS 解析失败 / TLS 证书 / 401 鉴权 / 超时 / 实例不匹配，各给可执行文案。
4. 新增扫描脚本 `scripts/scan-stale-cache.py` 输出「持久化读取点清单 + 是否附近有核对」，
   清单进 CI 产物（先不清零，作为 review 清单）。
5. 同类问题清查表（见下）逐条标注：已修 / 待修 / 确认安全。

**非目标**

- 不做「缓存全删」。缓存对启动速度与离线可用性是必要的。
- 不做通用缓存框架（当前规模不值得）。
- 不改 Tailscale/Cloudflare 的传输方式本身。

## 参考实现（Prior art）

- **Kubernetes 控制器模式（reconcile loop）**：期望状态 vs 实际状态，差异即修；
  **采用**其思想：缓存=期望，环境=实际，**每次对外暴露前做一次 diff**；**不采用**常驻循环（我们是单机进程）。
- **Terraform `refresh`**：apply 之前先刷新远端真实状态，防止按过期 state 操作；
  **采用**其「先刷新再动作」的顺序原则。
- **iOS `NWPathMonitor`/`URLError` 分类**：系统已给出 `cannotFindHost`/`dnsLookupFailed`/`secureConnectionFailed`；
  **采用**：App 不再吞掉这些分类，转成人话。
- 本仓库既有先例：`HostMerge`（同一机器多地址）、`identity` 核对（连错实例）、
  `cloudflare` 60 秒自愈 —— 都是同一族思路，本 spec 把它固化成规则。

## 方案

### 规则（四条，写进 AGENTS.md）

1. **缓存只是提示**：任何从磁盘/UserDefaults/Keychain 读出来的**地址、端口、模式、凭据**，
   在用于网络动作或展示给用户之前，必须有一次与真实环境的核对。
2. **核对以环境为准**：不一致时**改缓存**，不要改环境；并写一条人类可读日志（含 old → new）。
3. **核对失败要可见**：核对本身失败（CLI 不可用/超时）时，**退回缓存但标记 degraded**，不假装正常。
4. **错误要分类**：用户看到的「连不上」必须能区分 DNS / TLS / 401 / 超时，文案指向下一步动作。

### 批次 P1：插件侧 reconcile（已完成 + 待补）

已合（`17a35fc`）：

- `lib/tailscale-url.js`：`normalizeDNSName` / `cachedUrlHost` / `resolvedUrl`（5 条单测）
- `tailscaleStatus()`：有缓存也用 `Self.DNSName` 校正，变化即回写 `tailscale.json` + 日志

待补（本 spec 的核心新增）：

| 状态 | 核对方式 | 失败处理 | 测试 |
| --- | --- | --- | --- |
| `proxy-port`（上次端口） | 启动时 `selectProxyPort` 探测可用性（已有） | 换端口 → 写 instance.json degraded | 已有 2 条，补「端口被占用」用例 |
| `mode.json` 的 `mode` | 生成状态前核对：cloudflare 隧道活着吗 / tailscale serve 指向本端口吗 | 不死信任：state=degraded + 明确 error | 新增 `test/mode-reconcile.test.js` |
| `tailscale serve` 指向 | 每次出码前读 `serve status`，端口不是本实例 → 重新指向 | 指向失败 → error 可见 | 新增 `test/serve-reconcile.test.js` |
| `devices.json` | 设备令牌是否仍被接受（现有 `identity` 401 路径） | 清该设备并提示重扫 | 已有路径，补单测 |

### 批次 P2：客户端错误分类

- `ConnectionModel+Connect`：把 `URLError.code` 映射成 5 类（DNS / TLS / 超时 / 401 / 其他），
  文案分别指向「重新扫码 / 检查证书 / 检查网络 / 重新登录 / 复制诊断」。
- 保存的主机地址**过期**时（DNS 失败）：在连接页把该主机标黄并给「更新地址（重新扫码）」按钮。
- **测试**：`DSHKIT` 新增 `ConnectionErrorClassifier`（纯逻辑，输入 URLError.Code + HTTP status → 类别），
  6 条单测；App 侧只做展示。

### 批次 P3：清单与门禁

- `scripts/scan-stale-cache.py`：输出「持久化读取点 + 是否有核对」清单（已实现，61 处 / 38 处待看）。
- 每个高危项在 spec 里登记：**已修 / 待修 / 确认安全（说明理由）**。
- 待清单稳定后，把「已知高危项必须调用对应 reconcile 函数」升级为 preflight 门禁
  （通过函数名白名单，而不是语义判断）。

## 测试计划

| # | 测试 | 位置 | 断言 |
| --- | --- | --- | --- |
| T1 | 域名变化 → 用新域名并回写 | `plugin/test/tailscale-url.test.js` | 已实现（5 条） |
| T2 | 端口被占用 → degraded | `plugin/test/instance.test.js` | 已实现（3 条） |
| T3 | serve 指向别的端口 → 重新指向 | `plugin/test/serve-reconcile.test.js` | 输入 serve 文本 → 需要重指向 |
| T4 | mode=cloudflare 但隧道 error → 状态 degraded | `plugin/test/mode-reconcile.test.js` | 不返回 ready |
| T5 | URLError 分类 | `DSHKit/Tests/.../ConnectionErrorClassifierTests.swift` | 6 条 |
| T6 | 清单脚本可运行且输出稳定 | `scripts/scan-stale-cache.py`（手工跑） | 退出码 0、条目数 > 0 |

## 预估工时

- P1：**90 分钟**（3 个 reconcile + 单测）
- P2：**70 分钟**（分类器 + 单测 + 两处文案）
- P3：**80 分钟**（清单 + 登记 + 文档）
- 合计 **240–320 分钟**

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| reconcile 增加出码延迟（多一次 CLI 调用） | 测量 pair 生成耗时（目标 < +300ms） | 缓存 TTL + 异步校正 |
| Tailscale CLI 不可用导致误判 | 单测覆盖「CLI 失败」分支 | 退回缓存 + degraded 标记（规则 3） |
| 错误分类文案过多，界面变吵 | 真机走查 5 类错 | 合并为 3 类 |

## 被否决的方案

1. **只加 TTL（例如 5 分钟过期）**：本次故障是「设备名变了但缓存没过期」；TTL 到期前仍然错，
   到期后还得先撞一次错误。**否决**：TTL 解决的是「新鲜度」，不是「正确性」。
2. **只在连接失败时重试/刷新**：用户已经看到「未连接」了，属于事后补救；
   出码前校正才能让错误不发生。**否决**。
3. **删掉所有缓存**：每次启动都探测 Tailscale/Cloudflare，冷启动会明显变慢，
   且离线时无法展示上次地址。**否决**。
4. **什么都不做，写进 FAQ**：这是 P0 级静默失效，对 App Store 用户完全不可接受。**否决**。

## 同类问题清查（P3 登记表，随实现更新）

| 位置 | 状态 | 结论 |
| --- | --- | --- |
| 插件 `tailscale.json` 地址 | ✅ 已修（17a35fc） | 出码前用 DNSName 校正并回写 |
| 插件 `proxy-port` | ⚠️ 待核实 | 已有探测；需补「上次端口被占用」用例 |
| 插件 `serve` 指向 | ⚠️ 待修 | 出码前核对端口；插件 0.9.7 只在启动时对齐一次 |
| 插件 `mode.json` + 隧道状态 | ⚠️ 待修 | 模式与真实隧道可能不一致（自愈只覆盖 cloudflare） |
| App 保存的主机地址 | ⚠️ 待修 | 域名失效时只显示「未连接」，无更新入口 |
| App `NotificationBridge` 恢复地址+Pin | ⚠️ 待修 | 用旧地址静默 connect，失败后无提示 |
| App 设备令牌 | ✅ 已覆盖 | 401 → 提示重新扫码 |
| App 实例 id | ✅ 已覆盖 | identity 核对 + 不匹配报错 |
| App 语言/引导/布局等偏好 | ✅ 安全 | 纯本地偏好，无环境依赖 |

## 未决问题

1. reconcile 的触发频率：只在出码/连接时，还是加 60 秒后台核对（Cloudflare 已有）？
2. 错误分类是否要展示「技术详情」（agent=DNS 失败）给高级用户？
3. 清单脚本是否进 preflight（先清单后门禁）？

## 追加教训（2026-11-30，同族问题第二批）

| 现象 | 根因 | 修法 | 提交 |
| --- | --- | --- | --- |
| App 实例核对永不生效、LAN 地址不更新 | `/identity` 没进免 cookie 白名单，被 DSH 层 401 拦掉 | 加入 `isLogin` 白名单 | `6ade82b` |
| 选择文件夹第一屏「读取目录失败」 | 宿主先消费请求体，插件 `readBody` 得空串 | `path` 改走 query，body 兜底；缺省 `~` | `69d73fd`、`402b2c2`、`11eb862` |
| 排查时看不到任何身份核对日志 | `recordDiagnostic` 只进内存 | 永久线索改 `DiagFileLog.log` | `6ade82b` |
| 恢复连接后 LAN 仍是旧端口 | 核对只挂在扫码/切换路径 | `restoreConnection` 后延迟触发 | `36c030a`、`e99a44f` |
| 设备令牌取不到就静默 return | 令牌按旧地址存 | 同主机其它地址回退 + 缺令牌写日志 | `e99a44f` |
| DSH 反复自己重启 | `launchctl submit` 的一次性作业被 launchd 反复拉起 | 脚本结束 `launchctl remove` 自身 | `36c030a` |
| 重启时弹「Terminal 想控制 App」 | 用 `osascript` 退出 | 改 `SIGTERM` | `767521c` |
| 导出报 `No Accounts / No profiles` | Xcode 未登录 | ASC API 建 profile + manual 签名 | 见 AGENTS 1.46 |
