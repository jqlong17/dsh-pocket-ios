# 发送失败的消息要有「删除」：允许用户主动丢弃，而不是只能重发

> **Status**：Accepted
> **起始日期**：2026-11-25
> **预估工时**：45 分钟（实际约 35 分钟）
> **对应提交**：`e9f5a73`（主体代码）+ `cb83adc`（工程文件与 UI 回归）

## 背景 / 问题

用户真机反馈（2026-11-25，截图：一条绿色气泡，下方只有「⚠ 发送失败 重新发送」）：

> 当 iOS 端有发送失败的消息的时候，缺少一个删除的按钮，这个失败的消息会一直存在在这里，
> 除非点击重新发送。

现状与根因（三处叠加，缺一不可）：

1. **发件箱里没有「用户丢弃」入口**：`DSHPocket/Session/ConnectionModel+Outbox.swift:176`
   只有 `retryPendingMessage`；`OutboxCoordinator` 虽有 `remove(rpcIds:)`，但只被
   「服务端确认 / 重试换新消息」调用。
2. **保留策略明确禁止删失败条目**：`DSHKit/Sources/DSHKit/Store/OutboxRetentionPolicy.swift`
   只有 `.serverConfirmed` / `.userCancelled` 返回 `true`，`.sendFailed` 返回 `false`。
   这是 2026-11-12「先删后发导致 6 条消息消失」事故后立的铁律——失败时必须留正文。
3. **失败气泡会被反复补回**：`restoreMissingOutboxMessages()`（`ConnectionModel+Outbox.swift:120`）
   按发件箱条目重建 pending 气泡，退出会话、重启 App 都会回来。

所以用户看到的「一直都在」不是渲染 bug，而是**设计上只给了重发、没给丢弃**。
当前唯一出口是点「重新发送」把它变成一条新消息；如果重发仍失败，失败态原样回来。

## 目标与非目标

**目标**

1. 失败态气泡下方除「重新发送」外，增加「删除」，点击后二次确认，确认后该气泡立即消失。
2. 删除会同时移除：内存气泡、该会话的失败标记、发件箱磁盘条目、随消息排队的图片副本。
3. 删除后退出会话、重启 App、网络恢复自动补发，都**不会**再把这条消息补回来。
4. 保留策略只新增「用户明确丢弃」这一条出口；网络失败、登录失效等自动路径仍禁止删除正文。

**非目标**

- 不给「发送中 / 已发出等待处理 / 待联网」加删除（发送中已有取消按钮，其余状态有各自收口，
  另立 spec）。
- 不改重发逻辑、不改自动补发策略、不改服务端协议。
- 不做「删除后可撤销」（没有可靠的本地回收站设计，先不做）。

## 参考实现（Prior art）

- **Apple HIG · Action sheets**（<https://developer.apple.com/design/human-interface-guidelines/action-sheets>）：
  会破坏用户数据的按钮用 destructive 样式并放在显眼位置；不可恢复的数据丢失要先让用户确认。
  **采用**：`.alert` + `Button(role: .destructive)`（与删除主机一致），文案说明「删除后无法恢复」。
  实测 `confirmationDialog` 在本机型上只渲染 destructive 按钮、没有可见的「取消」，
  所以改用 alert（结构上保证有取消）。
- **本仓 `cancelSend`**（`DSHPocket/Session/ConnectionModel+Send.swift:128`）：
  用户取消时先回填草稿、再删本机副本，证明「用户主动意图可以突破保留策略」是既有语义。
  **采用**：把这条语义显式化为 `.userDiscarded`，而不是复用 `.userCancelled`
  （取消会把正文退回输入框，删除不会，两者不能混）。
- **本仓 `ConnectView` 删除主机**：destructive alert 二次确认。**采用**同样的交互习惯。

**不采用**：滑动删除。消息行在 `ScrollView` 里、没有 List 的 swipeActions；
为一行失败提示引入滑动容器会改变整条时间线的滚动手势，代价远大于收益。

## 方案

### 第 1 步：保留策略新增「用户明确丢弃」（DSHKit，可单测）

- 做什么：`OutboxRetentionPolicy.RemovalCause` 增加 `.userDiscarded`，`canRemove` 返回 `true`；
  其余失败类 cause 保持 `false`。
- **为什么这么做**：删除必须经过一个**显式命名的用户意图**，这样「自动路径永远不删失败正文」
  的约束仍然写在类型里，未来加自动清理时不会顺手复用 `.sendFailed`。
- **为什么不那样做**：不复用 `.userCancelled`——那会让「取消发送」和「删除失败消息」共用
  一个语义，日后改取消行为（例如取消要保留草稿）会误伤删除。
- 改动范围：`DSHKit/Sources/DSHKit/Store/OutboxRetentionPolicy.swift`、
  `DSHKit/Tests/DSHKitTests/OutboxRetentionPolicyTests.swift`。

### 第 2 步：模型层提供 discardFailedMessage

- 做什么：在 `ConnectionModel+Outbox.swift` 新增
  `discardFailedMessage(_ message: PocketMessage)`：
  仅当 `pendingSendState(for:) == .failed` 时执行；清 `failed/acked/queued` 标记、
  移除气泡、`removeOutbox`（连带图片）、必要时清 `conversationError`，并写诊断日志。
- **为什么这么做**：删除是一个跨「内存状态 + 磁盘发件箱 + 图片目录」的事务，
  必须收在一个 `@MainActor` 方法里，UI 只负责触发。
- **为什么不那样做**：不在 View 里直接改 `messages` 和 `outbox`——View 拿不到发件箱，
  也容易漏清标记，重启后又被 `restoreMissingOutboxMessages` 补回来。
- 改动范围：`DSHPocket/Session/ConnectionModel+Outbox.swift`。

### 第 3 步：把 pending 状态行抽成独立 View，并加删除

- 做什么：新增 `DSHPocket/Views/PendingSendStatusView.swift`，把
  `MessageRow.swift:496-519` 的状态 HStack 原样搬过去；失败分支增加「删除」按钮，
  点击弹 `.alert` 二次确认，确认后调用 `discardFailedMessage`。
- **为什么这么做**：`MessageRow.swift` 当前 597 行，已贴着架构检查的 600 行上限
  （`scripts/architecture-facts.sh` 的 `app` 阈值）。直接加按钮 + 确认弹窗会越线；
  抽出的又是一个有独立职责的组件（一行发送状态及其动作），不是 `+Feature` 碎片。
- **为什么不那样做**：不加确认、直接删——失败消息的正文往往就是用户刚打的长文，
  误触代价是不可恢复的；HIG 也要求破坏性操作可确认。
- 改动范围：`DSHPocket/Views/PendingSendStatusView.swift`（新增）、
  `DSHPocket/Views/MessageRow.swift`（删旧块、调用新 View）、
  `DSHPocket/Support/Localization.swift`（新增 3 条文案）、
  `DSHPocket.xcodeproj/project.pbxproj`（注册新文件）。

## 被否决的方案（Rationale & Alternatives）

| 方案 | 否决理由 | 否决依据 |
| --- | --- | --- |
| 只把「重新发送」换成「删除」 | 用户仍需要重发能力，二选一会让失败消息只能丢不能救 | 用户原话要的是「缺少删除」，不是替换重发 |
| 删除时把正文退回输入框 | 用户可能已经忘了这条内容，突然回填会覆盖当前草稿 | 与 `cancelSend` 的取消语义混淆 |
| 失败态直接删、不确认 | 误触即丢正文，且无撤销 | HIG action sheets / 本仓删除主机都二次确认 |
| **什么都不做** | 失败消息永久占位，只能靠重发「换一条」；重发再失败就永远清不掉 | 用户已明确反馈「一直存在在这里」 |

## 代价与风险（Drawbacks & Risks）

**代价**

- 多一个 View 文件与一个保留策略枚举值；`MessageRow` 少 24 行、多一处组件调用。
- 删除是不可恢复操作，用户误删后只能重新输入。

**风险**

| 风险 | 缓解措施 |
| --- | --- |
| 删除后 `restoreMissingOutboxMessages` 又补回来 | 删除必须同时 `removeOutbox`（本方案第 2 步），单测/手工都验证重启后不回来 |
| 自动补发在删除瞬间已把条目发出 | 删除先 `removeOutbox`；`flushQueuedSends` 在发每条前会再查候选集，能挡住绝大多数窗口。若请求已发出，服务端仍可能收到，历史里会出现真实消息（不会恢复失败气泡）——这是「其实已发出」，不是删除失败 |
| 新增 View 未注册进 Xcode 工程导致 CI 编译失败 | 按 AGENTS 3.5 显式 `grep pbxproj` 自检并 `git add DSHPocket.xcodeproj` |
| 文案漏英文 | `Localization.swift` 补三条英文；英文界面构建后手工看一眼 |

## 未决问题（Unresolved Questions）

- 是否也允许删除「已发出，等待处理」但长期不落库的消息？——需要单独定义超时语义，本次不做。
- 删除是否要提供「撤销」toast？——依赖本地回收站，成本高于收益，本次不做。

## 测试计划（先红后绿）

| 用例 | target（必须写） | 断言 |
| --- | --- | --- |
| `userDiscarded` 允许删除 | `DSHKit` `OutboxRetentionPolicyTests` | `canRemove(cause: .userDiscarded) == true` |
| 自动失败路径仍不允许删除 | 同上 | `.sendFailed == false`（回归，防顺手放开） |
| 删除后发件箱不再补发 | `DSHKit` `Store/OutboxTests` | `remove` 后 `contains == false`、`pending == []`；重建 `Outbox` 仍为空（模拟杀 App 重开） |
| 失败消息删除后重启不复活 | 手工（模拟器/真机） | 删掉 → 退出会话 → 杀 App 重进：气泡不在 |
| 删除确认可取消 | 手工（模拟器/真机） | 点「删除」→ 取消：气泡仍在、重发仍可用 |
| 删除后图片副本回收 | 手工 + 诊断日志 | `recordDiagnostic` 出现删除记录；`OutboxImageStore` 目录无该 rpcId |

## 预估工时

| 项 | 分钟 |
| --- | --- |
| 定位根因、读保留策略与发件箱路径 | 8 |
| spec + 红测试 | 10 |
| DSHKit 策略与测试 | 5 |
| App 模型方法 + 抽 View + 确认弹窗 + 文案 | 15 |
| 构建、`swift test`、架构检查、模拟器验证 | 7 |
| **合计** | **45** |

## 验收记录（2026-11-25）

| 项 | 结果 |
| --- | --- |
| `swift test`（DSHKit） | ✅ 全绿（含新增 `userDiscarded`、`testRemovedEntryStaysGoneAfterReload`） |
| `./scripts/preflight.sh` | ✅ 6 通过 / 0 失败（插件单测 115、架构检查、shell 检查） |
| 架构检查 `check-architecture.sh` | ✅ 182 个文件通过；`MessageRow` 568 行（原 597） |
| `testDeleteFailedMessage`（模拟器） | ✅ 失败气泡有「删除」→ 确认 → 气泡与按钮消失 |
| `testDeleteFailedMessageCanCancel` | ✅ 取消后失败气泡与「重新发送」原样保留 |
| 全量 `DemoFlowUITests` | ✅ 9 条（1 条需真实会话跳过）0 失败 |
| 删除后重启不复活 | ✅ `Outbox` 删除后重建实例仍为空（单测）；UI 走同一 `removeOutbox` 路径 |
| 删除后图片副本回收 | `removeOutbox` → `OutboxCoordinator.remove(deleteImages: true)` → `OutboxImageStore.delete`（代码路径） |
| 实际用时 | 35.1 分钟（预估 45，偏差 0.78×） |
