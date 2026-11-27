# 已回答的问题卡回到会话又弹出来：按 DSH 投影规则重建「已回答」

> **Status**：Implemented
> **起始日期**：2026-11-24
> **预估工时**：100 分钟（实际约 30 分钟）

## 背景 / 问题

用户报（2026-11-24，截图 `docs/question-reappear.jpg`）：「我已经选择了选项，但每次回到对话，
它还会再跳出来让我选择。」

现状：`ask_user_question` 卡片由 `tool/call` 事件驱动显示，是否「已回答」只记在
`ConversationState.answeredQuestionCallIds`（**纯内存**）。重进会话时 `open()` 会起实时协调器，
它的**快照**（`SessionUpdate.snapshot`）把历史步骤重放一遍，`tool/call` 又走一次 `noteAsked`；
如果这次快照里没有该问题的 `tool/result`（步骤窗口截断，或回答是「迟到回复」），
而内存里的 `answeredQuestionCallIds` 又因为重启/新会话实例丢了，卡片就重新出现。

**关键证据（DSH 官方投影的判定，`packages/interaction/user-questions/src/projection.ts`）**：

- `tool/call` → 进入 `active`；
- `tool/result`：结果是 `{"pending":true}` 或错误码 `TOOL_OUTCOME_UNKNOWN` → 仍是 `continued`（**可回答**）；
  有答案批次 → `settled`；其它成功结果（无 `answers`）→ 从 `active` 移除；
- `user/message` 且 **`source.kind == "user-question-reply"`** → 用 `source.callId` 结算。

也就是说：**「已回答」是会话日志里的事实**，不该只存在内存里。我们既没解析
`user-question-reply` 消息，历史路径的 `applyStep(.toolResult)` 也完全没通知问答卡——
重放时自然把答过的问题又抬出来。

## 目标与非目标

**目标**

1. 从日志重建「已回答」：解析 `user/message` 的 `source.kind == "user-question-reply"`，
   用 `source.callId` 结算（覆盖 App 重启、电脑端回答、步骤窗口截断）。
2. `tool/result` 只有**非 pending** 结果才结算；`{"pending":true}`（超时后仍可回答）保持卡片。
3. 三条记录摄入路径都生效：`loadHistory`（HTTP 分页）、实时快照（WS）、发送后轮询。

**非目标**

- 不在本地持久化已回答 callId（官方投影的语义是「日志即事实」，回复消息落盘后自然正确）；
- 不把问答回复渲染成对话气泡（Web 端会渲染成用户样式气泡，另立 spec）；
- 不改卡片 UI、不改回答提交通道（`$events` 回传）。

## 参考实现（Prior art）

- **DSH `userQuestions` 投影**（上面引用的源码）：本次的判定基准；`settleQuestion` 只认三种事件。
- **同仓参考客户端 `docs/参考项目/dsh-mobile`** 的 `QuestionAnswerProjection.kt`：
  从持久化事件里还原问答，注释写明「不依赖当前设备是否提交过回答」，同样认
  `user/message.source == "user-question-reply"` 与 `tool/result` 的答案 JSON。

**不采用**：订阅 `userQuestions` 投影本身——当前 App 的同步层没有接 session projections 通道，
为这一个卡片引入整条投影通道属于大改（另立 spec）。

## 方案

### 第 1 步：把两条判定写成纯逻辑（DSHKit，可单测）

- `DSHDecoding.questionReplyCallId(fromEvent:)` / `(fromRecord:)`：只对
  `type == "user/message"` 且 `source.kind == "user-question-reply"` 返回 `source.callId`。
- `DSHMessage` 增加 `sourceKind` / `sourceCallId`，并**允许** `user-question-reply`
  通过解码（此前被 `kind == "user"` 过滤掉，这正是问题永远解不开的原因）。
- `QuestionAnswerReplay.isPendingResult(text:)`：解析 `{"pending":true}`（超时未答，仍可回答）。

### 第 2 步：三条摄入路径都结算

- **HTTP 分页**：`mergeSteps(from:)` 一开始就扫描 `questionReplyCallId(fromRecord:)`
  → `noteQuestionSettled(callId:)`。三条路径（历史、实时快照兜底、发送后轮询）都走它。
- **实时快照**：`applyCoordinatorUpdate(.snapshot/.messages)` 里先结算 `sourceKind == "user-question-reply"`
  的消息，再把它们从渲染列表里剔除（回复内容是 JSON，不能当气泡显示）。
- **`tool/result`**：`applyDSHStep` 与历史路径的 `applyStep` 都改成「非 pending 才结算」，
  让 `{"pending":true}` 继续保持可回答（与官方投影一致）。

## 被否决的方案（Rationale & Alternatives）

**A. 只在本地持久化 `answeredQuestionCallIds`（UserDefaults）** —— 治不了「电脑端已回答」
和「步骤窗口截断」，而且和官方语义（日志即事实）不一致；重启前一刻的回复还没落盘时又会误判。**否决。**

**B. 打开会话时问服务端「这个问题还有效吗」** —— `userQuestions/answer` 没有查询接口，
投影在 `session/page` 的 projections 里，接入是另一条大改。**否决（本次）。**

**C. 用「本轮已结束」兜底隐藏** —— 问题可能在轮次内继续等待，这正是要修的场景。**否决。**

## 代价与风险（Drawbacks & Risks）

| 风险 | 处理 |
| --- | --- |
| 回复消息在记录窗口之外，日志里看不到 | 该问题本来就已经不在步骤窗口里，卡片不会被抬出来；不需要额外处理 |
| `TOOL_OUTCOME_UNKNOWN` 未识别，可能误结算 | 该错误只在 Host 恢复会话时合成，极罕见；代码里留下注释，真遇到再连同错误码一起修 |
| 回复消息被当成普通用户气泡渲染 | 摄入时按 `sourceKind` 剔除，并有单测覆盖 |

## 测试计划（先红后绿）

**target**：`DSHKit/Tests/DSHKitTests/QuestionReplyDecodingTests.swift`（新增）

1. `questionReplyCallId` 认得 `data.source` 与 `data.message.source` 两种位置
2. 普通用户消息、assistant 消息、缺 `callId` → nil
3. `DSHMessage` 能解出 `user-question-reply`（带 `sourceKind`/`sourceCallId`），普通注入消息仍被过滤
4. `isPendingResult`：`{"pending":true}` → true；答案批次/非 JSON → false

**手工验收（真机，需电脑端触发 ask_user_question）**

5. 回答后退出会话再进：卡片不再出现（同一 App 进程）
6. 回答后杀掉 App 重开再进：卡片不再出现（重启）
7. 电脑端回答后手机进会话：卡片不再出现
8. 超时未答（`{"pending":true}`）后进会话：卡片仍在，仍可回答

## 预估依据

| 项 | 分钟 |
| --- | --- |
| 读 DSH 投影源码 + 定位三条摄入路径 | 25 |
| DSHKit 解码/判定 + 单测 | 25 |
| App 三条路径接线 | 30 |
| 构建、回归（494 例）、架构检查、文档/检查点 | 20 |
| **合计** | **100** |

## 验收记录（2026-11-24）

| 项 | 结果 |
| --- | --- |
| `swift test`（DSHKit 全量） | 501 tests，0 failures（本 spec 新增 7 例） |
| `./scripts/check-architecture.sh` | ✅ 通过（181 个文件） |
| 构建 | 模拟器 Debug 构建通过 |
| 渲染回归 | demo-1 截图与修复前一致（`/tmp/after-question-fix.png`） |
| 真机验收 #5（退出再进不重复） | ✅ 2026-11-24 1.1.1 (11)：回答后退出会话再进，卡片未再出现 |
| 真机验收 #6（杀进程重进） | ✅ 2026-11-24 1.1.1 (11)：杀掉 App 重进会话，卡片未再出现 |
| 真机验收 #7（电脑端回答） | ⬜ 待验 |
| 真机验收 #8（超时 pending 仍可回答） | ⬜ 待验 |

**实测发现**：窗口内回答落盘为 `tool/result`（正文 `{"answers":…}`，`toolCallId` 一致），
`user-question-reply` 只出现在超时后的迟到回答——两条分支都在本次改动里，各覆盖一种场景。

**注意**：本轮只修了「重进会话再弹出」；把问答回复渲染成用户样式气泡（Web 端行为）
不在本次范围，已写入非目标。
