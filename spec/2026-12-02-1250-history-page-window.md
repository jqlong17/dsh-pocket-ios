# 历史分页按「轮次」取：工具调用不能占掉配额

> **Status**：Accepted（2026-12-02 12:39 用户反馈「历史还是看不到，上滑也加载不出」，12:46 追加「工具调用不应该算轮次」「按消息类型过滤」）
> **起始日期**：2026-12-02
> **预估工时**：120 分钟
> **对应提交**：`d8a81b7`
> **对应问题**：真机打开大会话只剩最后一条消息；上滑加载不出更早历史

## 背景 / 问题

上一份 spec（`2026-12-02-1225-history-baseline-resilience`）把「基线失败静默」修成了
「重试 + 可重试提示」，但**根因不在失败**。真机仍是空白，实测数据（本机 DSH + 真实会话）：

```
session/page maxMessages=24  → 185 records、24 条 assistant/message、0 条 user/message
其中「有正文、能被客户端解码成气泡」的消息：1 条
session/page maxMessages=10（上滑）→ 仍是同一段工具事件，新增可见消息：0 条
```

三层原因：

1. **按「消息条数」取页，而工具调用会占满条数**。一个工具密集的轮次里，
   大多数 `assistant/message` 只有 `tool-call`、没有正文；客户端解码时按设计丢弃它们
   （它们属于「过程」，不是气泡）。24 条消息可能只换来 1 条可见消息。
2. **上滑一次只翻 10 条**（`olderPageSize = 10`），翻到的还是同一段工具事件；
   而「这页有没有新增」的判据要的是**可见消息**变多，于是立刻判定「到底」。
3. 服务端**没有**按事件类型过滤的参数（`SessionPageRequest` 只有 address / beforeSeq /
   throughSeq / maxMessages / turnWindow），所以「只拉消息」在协议层做不到；
   能做的是：用 `turnWindow` 让一页跨过足够多的轮次，并在客户端丢弃不用的过程步骤。

## 目标与非目标

**目标**

1. 历史页请求带 `turnWindow: { minMessages: 50, minTurns: 2 }`——一页至少跨两轮，
   不会取回一整页「只有工具调用」的助手消息。
2. 基线一次连续取页，直到**可见消息**达到 20 条，或没有更多历史，或取满 3 页。
3. 上滑一次连续翻页，直到出现**新的可见消息**（最多 3 页）——工具调用不算数。
4. 精简模式（`showToolProcess == false`）不保留历史里的过程步骤；**问答调用
   （`ask_user_question`）例外**，它是需要用户操作的卡片，不是过程。
5. 基线在后台跑，不阻塞实时帧接收（正在生成的回复不能被历史拉取拖慢）。

**非目标**

- 不改渲染、不改 24 条常驻上限（切走仍裁到 24）。
- 不做服务端过滤（协议没有）；不等 DSH 加字段。
- 不改 follow 首帧大小（WS 单帧在公网隧道上有大小限制，历史交给 HTTP 基线）。

## 方案

1. `DSHKit/Protocol/SessionPageQuery.swift`（新）：统一构造 `session/page` 的 request，
   固定 `turnWindow`；`minMessages` 取 `min(50, maxMessages)`（DSH 约束：不得超上限）。
2. `DSHClient.page` 改用它；`SyncConfig.historyPageSize = 100`（与 `maxMessages` 分离，
   后者继续只给 follow 首帧用）。
3. 协调器：
   - `loadBaseline` 循环取页（最多 3 页、首屏目标 20 条可见消息），失败重试只作用于第一页；
   - `loadOlder` 循环翻页（最多 3 页）直到可见消息变多；
   - 基线用 `Task` 异步起，不挡 `receiveLoop`。
4. `SyncConfig.historyIncludesSteps`：精简模式为 false，合并页时跳过 `.step`（问答调用除外）。
   App 侧 `applyRecords` 同样过滤，实时帧路径不受影响（当前轮次的过程仍然需要）。
5. App：`historyPageLimit = 100`，两处兜底 `session/page`（发送后轮询、断流兜底）同步改。

## 测试计划

| # | 测试 | target | 断言 |
| --- | --- | --- | --- |
| T1 | 请求必带 turnWindow | `SessionPageQueryTests` | minMessages 50 / minTurns 2 |
| T2 | minMessages 不超上限 | 同上 | maxMessages=10 → minMessages=10 |
| T3 | 游标只在需要时出现 | 同上 | beforeSeq/throughSeq 可选 |
| T4 | 上滑页大小 | `SyncCoordinatorTests.testOlderPageUsesHistoryPageSize` | 请求 100 条，不是 10 |
| T5 | 精简模式丢步骤 | 同上 `testCompactBaselineSkipsToolSteps` | steps 为空、消息保留 |
| T6 | 问答调用保留 | 同上 `testCompactBaselineKeepsQuestionCalls` | steps = 1 |
| T7 | 完整模式保留步骤 | 同上 `testFullModeKeepsToolSteps` | steps = 1 |
| U1 | 真实会话打开 | 模拟器连本机 DSH | 历史 27 条可见消息（诊断：`历史基线已加载（27 条）`） |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 一页变大（实测 100 条消息 = 754 records ≈ 1MB） | 模拟器/真机计时 | 降 `historyPageSize` 或 `baselinePageBudget` |
| 连续翻页在弱网下变慢 | 真机断网重连 | 预算降到 2 页；或首屏目标降到 10 条 |
| 精简模式丢弃历史步骤，切到完整模式后看不到旧过程 | 切换开关 | 重新打开会话即按新设置加载；或改为只丢弃 toolResult |
| 基线异步化后快照与实时帧乱序 | 现有 S01/S04/S23 回归 | 合并按 seq 去重，已有测试覆盖 |

## 被否决的方案

| 方案 | 否决理由 |
| --- | --- |
| 只把 maxMessages 调到 300 | 页更大且仍可能被工具事件占满，不解决「可见消息为 0」 |
| 等 DSH 加「按类型过滤」 | 协议没有该字段；用户现在就要能看历史 |
| 客户端按事件类型丢弃所有非消息事件 | 会丢标题、步骤、问答状态；只能按需丢「过程」 |
| 服务端 `hasMore` 判到底 | 历史实测不可靠（10357 条的会话回 false） |
