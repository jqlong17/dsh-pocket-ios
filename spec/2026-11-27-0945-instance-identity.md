# 实例身份（instanceId）与固定域名：解决「多实例连错」与「地址重启即变」

> **Status**：In Review
> **起始日期**：2026-11-27
> **预估工时**：P1 210–280 分钟；P2 120–180 分钟（含写测试、实现、验证）
> **对应提交**：（Accepted 后回填）
> **来源 Issue**：`jqlong17/dsh-pocket-ios#1`（多实例/端口冲突静默连错）、`#2`（Cloudflare 固定域名）

---

## 背景 / 问题

**证据一（Issue #1，用户 `akio3976`，2026-11-24）：**

> 「dsh 0.2.1-rc.2 安装插件后，第一次成功连接并导入对话；0.1.7-rc.1 安装后，默认端口被占用，
> 新实例对话无法导入。」
> 原标题：「多实例 端口被占用时静默失败：第二个实例的二维码指向别的实例」。

**推论（需在 P1 用日志复现确认）：** 插件端口被占用后**静默换端口**，但二维码/配对链接仍按
「请求端口或旧记录」生成，于是**手机连到了另一个实例**，界面不报错。

**证据二（Issue #2，用户 `mofeiss`，2026-11-24）：**

> 「Cloudflare 方式现在用的是 quick tunnel，地址在 DSH 每次重启后都会变
> （`xxx-yyy.trycloudflare.com`），手机端配对时保存的是这个地址，电脑一重启……就失效。」

**我们自己的复现记录：** 2026-11-26 手机上保存的
`america-wet-lightweight-noticed.trycloudflare.com` 变成 NXDOMAIN，插件没有任何自愈；
随后补的 60 秒自愈**只能重启隧道换一个新随机地址**，并不能让地址稳定。

**共同根因：** 客户端只按 **`machineName`（hostname）** 识别「这是哪台 DSH」。
同一台机器跑两个实例时 hostname 完全相同 → 归组逻辑把它们并成一台 → **连错实例且无提示**；
而 quick tunnel 的**地址与实例没有稳定绑定** → 重启即失效。

---

## 目标与非目标

**目标**

1. 每个插件实例有稳定 `instanceId`（跨重启不变），通过响应头与端点暴露。
2. 客户端归组键从 `machineName` 改为 `instanceId`（缺失时回退 `machineName`，兼容老插件）。
3. 端口被占用时**不再静默**：实例标记 `degraded`，配对响应带 `actualPort` 与原因，面板显红字。
4. 客户端连接成功后**核对 `instanceId`**；不一致时**明确报错并保留原连接**（不静默切换）。
5. Cloudflare 可选「固定域名（命名隧道）」，重启后地址不变；**校验失败直接报错，不回退 quick**。

**非目标（这次不动）**

- 不改 `DirectoryPickerView` / `WorkspacePickerSheet`。
- 不做多账号、不做中继服务（我们不运营中继，见 `docs/参考项目` 中对 `ds-harness-remote` 的结论）。
- 不做「App 内引导登录 Cloudflare」——CF 凭证不进 App。
- 不改 Markdown 渲染、不改输入框（那是另一份 spec）。
- 不做「自动拆分已被合并的错误主机」（缺证据，另开 spec）。

---

## 参考实现（Prior art）

- **`liguobao/ds-harness-remote`**（MIT，本周 GitHub trending）：同一份 Noise 密文跨
  LAN/P2P/TURN/Relay 传输，**设备身份用本地 pin 公钥**，服务端只转发密文。
  **采用**：身份与传输解耦的思路（instanceId 只标识实例，不参与加密）。
  **不采用**：Noise 本身（P1 不引入新加密层，继续依赖 TLS + 设备令牌）。
- **Cloudflare 官方 `cloudflared` 文档**：`tunnel run <tunnelId> --config` 与
  `tunnel --url`（quick）是两套启动方式；命名隧道的地址由 DNS 路由决定，与进程无关。
  **采用**：named 模式用 config 驱动，地址来自配置的 hostname。
- **本仓库既有实现**：`plugin/lib/cloudflare.js`（quick tunnel 解析日志拿 URL）、
  `DSHKit/Sources/DSHKit/Hosts/HostMerge.swift`（按机器名归组，2026-11-25 加）。

---

## 方案

### 批次 P1：实例身份 + 端口冲突显式化（修 #1）

**1. 插件 `plugin/lib/instance.js`（新）**

- `loadOrCreateInstanceId(profileDir)`：读 `instance.json`；没有则生成 UUID v4 并落盘。
  **为什么落盘而不是每次启动生成**：只有跨重启稳定，客户端才能把它当归组键；
  否则每次重启都变成「新实例」，历史主机全变孤儿。
- `recordPort({requested, actual})`：写回 `instance.json`。
  `degraded = requested !== actual`。
- 文件内容：`{ id, createdAt, requestedPort, actualPort }`。**不写任何地址/token**（硬性禁止）。

**2. 端口占用处理：换端口 + 明确标注（不直接退出）**

- **为什么换端口**：用户确实会跑多实例，直接退出等于「第二实例不可用」，成本更高。
- **为什么必须标注**：静默换端口正是本 Issue 的根因；标注让「我连的是哪个」可见。
- `startServer` 拿不到请求端口时：记录 `requestedPort/actualPort`，**同时写一条 warn 日志**，
  **不修改任何已保存的地址**。

**3. 暴露身份**

- `modeStatus()` 增加 `instanceId`、`port`、`degraded`、`degradedReason`。
- 配对（302）与 `refresh` 响应头加 `x-dsh-instance`；`telemetry` 载荷加同字段。
- 新增 `POST /dsh-pocket-ios/identity`（设备令牌鉴权），返回
  `{ instanceId, machineName, port, mode, degraded }`。
  **为什么另开端点**：客户端连上后要核对「我连的是不是配对时那台」，
  只靠响应头在 WebSocket/流式路径上拿不到。

**4. 客户端归组与校验（DSHKit 纯逻辑 + app 编排）**

- `DSHKit/Sources/DSHKit/Hosts/InstanceIdentity.swift`（新）：
  `normalize(header:) -> String?`（trim、空串视为 nil、长度上限 64）。
- `HostMerge` 改签名：`duplicateGroups(machines: [String?])` →
  `duplicateGroups(keys: [String?])`，**调用方先算 key**：`instanceId ?? machineName`。
  **为什么不改 HostMerge 内部**：保持它是纯分组函数，兼容性与可测性最好。
- `SavedHost` / `SavedEndpoint` 各加 `instanceId: String?`（Codable 向后兼容，缺字段即 nil）。
- 配对成功：从响应头捕获 `instanceId`，写入该 endpoint 与 host。
- 连接成功后：调 `identity` 核对；不匹配 → `errorMessage =
  "连到了另一个 DSH 实例（…），已保持原连接"`，**并回滚到切换前状态**。
- 老数据迁移：首次成功连接时回填；**不要求用户重扫**（`instanceId == nil` 时按机器名归组）。

**5. UI**

- 主机名后缀：当同一 `machineName` 下有 ≥2 个 `instanceId` 时，显示「· 端口 NNNN」。
- 主机行新增状态色：`degraded`（黄）、`实例不匹配`（橙）。
- 删除语义三分离：删单地址（可 undo 3 秒）/ 删整台（不可 undo）/ 删当前实例（文案加警告）。
- 设置页：显示 8 位 instanceId（默认折叠），degraded 实例有「查看详情」。
- 会话页顶部显示「DSH · <名称> · <端口>」。

### 批次 P2：Cloudflare 命名隧道（修 #2）

**1. 插件 `plugin/lib/cloudflare-named.js`（新）**

- `validateNamed({hostname, tunnelId, credentialsFile})`：hostname 合法、id 非空、
  credentials 文件存在且可读 → 返回 `{ok}` 或 `{ok:false, reason}`。
- `buildRunArgs({tunnelId, credentialsFile})`：返回
  `["tunnel","--config",<file>,"run",<tunnelId>]`。
- **为什么不用 `--url`**：`--url` 是 quick tunnel，地址随机，正是 Issue #2 的问题。

**2. 模式选择与地址来源**

- 配置 `cloudflare.mode: "quick" | "named"`；named 时 `modeStatus().address = "https://<hostname>"`。
- **校验失败不回退 quick**（与用户既有原则一致：不降级掩盖问题）；面板红字显示原因。
- quick 模式保留，但**地址变化时**在 `modeStatus()` 里标 `addressRotated: true`，
  客户端据此提示「临时地址已变化，请重新扫码」。

**3. 面板**

- 连接方式加第二档「固定域名（需 Cloudflare 账号）」+ 三个输入框 + 「测试连接」。
- 面板顶部：degraded 红条；实例信息卡（id 可复制 / 请求端口 / 实际端口）。

---

## 测试计划（TDD：先写失败测试，再实现）

> 规则：每个 ✅ 行先写成**失败测试**，再写实现让它转绿。测试文件名即 target。

### DSHKit（`cd DSHKit && swift test`）

| # | 测试 | 文件 | 断言 |
| --- | --- | --- | --- |
| K1 | 不同 instanceId、同机器名 → 不合并 | `Tests/DSHKitTests/HostGroupingTests.swift` | `duplicateGroups` 返回空 |
| K2 | 同 instanceId、不同机器名 → 合并 | 同上 | 返回一组 |
| K3 | 全部 nil → 回退机器名 | 同上 | 按机器名分组 |
| K4 | 有 instanceId 时优先于机器名 | 同上 | 不出现跨实例合并 |
| K5 | header 规范化（空串/超长/空白） | `Tests/DSHKitTests/InstanceIdentityTests.swift` | 空串→nil；64 截断；trim |
| K6 | named 地址解析 | `Tests/DSHKitTests/TunnelAddressTests.swift` | `https://<hostname>`；quick 模式返回 nil |

### 插件（`cd plugin && npm test`）

| # | 测试 | 文件 | 断言 |
| --- | --- | --- | --- |
| P1 | instance.json 首次生成、二次读取同 id | `test/instance.test.js` | 两次 load 相等 |
| P2 | 端口冲突 → degraded + actualPort | `test/instance.test.js` | `degraded === true`，`actualPort` 为实际 |
| P3 | 文件不含地址/token | `test/instance.test.js` | 序列化结果无 `http`/`token` |
| P4 | named 参数正确 | `test/cloudflare-named.test.js` | 含 `run`、不含 `--url` |
| P5 | credentials 缺失 → 明确 error 且不回退 quick | `test/cloudflare-named.test.js` | `ok === false`，reason 非空 |

### iOS UI / 手工

| # | 验证 | target |
| --- | --- | --- |
| U1 | 同机两实例在列表显示为两台，名字带端口 | `DSHPocketUITests`（新增用例，需演示数据） |
| U2 | 删单地址 / 删整台 / 删当前实例 三种确认文案 | 手工走查（截图留档） |
| U3 | 实例不匹配时提示「已保持原连接」 | 手工走查（用两个真实实例） |

**通过标准**：以上全部绿 + `./scripts/preflight.sh` 7 项通过 + 手工走查截图。

---

## 预估工时

| 批次 | 预估 | 说明 |
| --- | --- | --- |
| **P1** | **210–280 分钟** | **插件 60 / DSHKit 40 / app 编排 60 / UI 60 / 验证 40** |
| **P2** | **120–180 分钟** | **插件 50 / 面板 60 / 验证 30** |

**（AI 预估系统性偏差大，实际值由检查点记录，事后用 `estimate-accuracy.sh` 校准。）**

---

## 风险与回滚

| 风险 | 验证方式 | 回滚 |
| --- | --- | --- |
| 归组键换成 instanceId 后，老主机变成多台 | 用真实存档跑一次连接，对比列表 | `HostMerge` 的 key 计算改回 `machineName` 一行 |
| `identity` 端点在某些网络下超时，导致误判「不匹配」 | 超时视为「未知」，**不阻断连接**，仅记录诊断 | 关掉核对开关（保留字段） |
| named 模式凭证格式不对导致 cloudflared 退出 | 启动前 `validateNamed` + 面板「测试连接」 | 切回 quick 模式（配置项） |
| instanceId 泄漏到日志 | 单测 P3 + 日志脱敏检查 | 回滚该日志行 |

---

## 被否决的方案

1. **端口被占用时直接退出**（而不是换端口标注）。
   否决理由：跑多实例是真实需求（Issue #1 用户就是两台）；直接退出等于让第二实例不可用。
   代价：需要额外做「degraded 可见性」，否则又是静默。
2. **在 App 内引导登录 Cloudflare**。
   否决理由：CF 账号凭证不该经过我们的 App（安全与审核风险）；且我们不是 CF 的代运营方。
   代价：用户配置门槛略高（需自己建隧道 + 放 credentials）。
3. **按「机器名 + 端口」当归组键**（不引入 instanceId）。
   否决理由：端口会变（换端口后同一实例被认为是新的）；且重启后端口可能不同。
   代价：必须落盘一个稳定 id。
4. **什么都不做**：Issue #1 会持续存在——静默连错实例，比连接失败更糟；#2 会让用户每次重启
   重扫二维码。两者都在放大「这产品不可靠」的印象。

---

## 决议（2026-11-27 用户拍板，原未决问题已关闭）

| # | 问题 | 决议 |
| --- | --- | --- |
| 1 | 删除单地址是否给 undo | **给，3 秒**（删整台不给） |
| 2 | instanceId 徽标是否常显 | **默认隐藏**，设置里可开 |
| 3 | degraded 实例是否拦截扫码 | **黄警告 + 扫码前二次确认**（不硬拦） |
| 4 | 手动合并两台实例入口 | **暂不做** |
| 5 | P2「测试连接」是否真拉起 cloudflared | **先只校验文件与域名**，不做连通性探测 |

## 未决问题（剩余）

1. 删除单地址是否给 3 秒 undo？（倾向给，成本低）
2. instanceId 徽标是否常显？（倾向默认隐藏，设置里可开）
3. degraded 实例是否在扫码前强制二次确认？（倾向黄警告 + 确认弹窗）
4. 是否需要「手动合并两台实例」入口？（暂不做）
5. P2 的「测试连接」是否需要真的拉起一次 cloudflared 做连通性验证？（可能太重，先只校验文件与域名格式）
