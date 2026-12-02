# 历史基线失败不能再静默：重试 + 明确提示 + 一键补拉

> **Status**：Accepted（2026-12-02 12:19 用户确认：「写测试用力，自己测，按这个改，改完推内测」）
> **起始日期**：2026-12-02
> **预估工时**：90 分钟
> **对应问题**：真机会话「只剩最后一条消息」，没有任何报错或加载提示
> **补充（2026-12-02 12:39）**：本 spec 修的是「失败静默」，不是根因。
> 真机仍看不到历史的根因是「按消息条数分页、工具调用占满配额」——
> 见 [`2026-12-02-1250-history-page-window.md`](2026-12-02-1250-history-page-window.md)。

## 背景 / 问题

**真机现象（2026-12-02 11:59 用户截图）**：打开会话后只剩最后一条消息，上方全空，
没有报错、没有加载中；同时该会话正在生成（「深度求索中 · 5 分 26 秒」）。

**代码路径**（`DSHKit/Sources/DSHKit/Sync/SessionSyncCoordinator.swift:118-124`）：

```swift
// HTTP 基线（失败不致命，WS snapshot 可补）。
if config.fetchHTTPBaseline,
   let page = try? await transport.snapshotPage(sessionId: sessionId,
                                                maxMessages: config.maxMessages) {
    applyPage(page, emitSnapshot: !emittedSnapshot)
}
```

三个问题叠在一起：

1. **`try?` 吞掉错误**：基线失败后既不重试，也不告知上层，日志里也没有（只有 `DiagFileLog` 里
   没有这一条）。
2. **「WS snapshot 可补」是假设，不是保证**：服务端快照只覆盖连上之后可见的尾部记录；
   尾部只有 1 条时，历史就是 1 条。S01 测试只验证了「快照恰好有全量」的情况。
3. **界面无法区分「会话就是空」和「历史没拉下来」**：两种情况在列表里都近乎空白，
   用户只能怀疑「历史丢了」。

## 目标与非目标

**目标（可验证）**

1. 基线请求失败后**自动重试 1 次**（共 2 次），仍失败才判定失败。
2. 成败都向上层发信号（`SessionUpdate.baselineLoaded` / `.baselineFailed(reason)`），
   并写一条诊断日志——**不再静默**。
3. 会话页在基线失败时显示一行「更早的历史没加载出来 + 重试」；
   重试只补拉历史（`retryBaseline`），**不重连、不清空已显示的消息**。
4. 失败不会被误报成空会话：空态文案「开始对话」在基线失败时不显示。
5. 有单测覆盖：双失败、失败后成功、首次成功、关闭基线、手动重试。

**非目标**

- 不改分页（`loadOlder`）、不改 24 条上限、不改渲染/精简策略。
- 不把基线失败升级成断线（会触发重连循环，代价远大于补一页历史）。
- 不做无限重试（弱网下会持续打服务器）。
- 不改服务端快照的语义（那是 DSH 侧的事）。

## 方案

### 1. 协调器：重试 + 信号（`SessionSyncCoordinator`）

```swift
private static let baselineRetries = 2
private static let baselineRetryDelay: Duration = .milliseconds(300)

private func loadBaseline(emitSnapshotOnSuccess: Bool) async {
    var lastError: Error?
    for attempt in 1...Self.baselineRetries {
        do {
            let page = try await transport.snapshotPage(sessionId: sessionId,
                                                        maxMessages: config.maxMessages)
            applyPage(page, emitSnapshot: emitSnapshotOnSuccess && !emittedSnapshot)
            emit(.baselineLoaded)
            return
        } catch {
            lastError = error
            if attempt < Self.baselineRetries { try? await clock.sleep(Self.baselineRetryDelay) }
        }
    }
    emit(.baselineFailed(reason: String(describing: lastError ?? SyncError.timeout)))
}

public func retryBaseline() async { await loadBaseline(emitSnapshotOnSuccess: true) }
```

- **为什么 2 次、间隔 300ms**：真机失败多是一次抖动/握手超时；再给一次机会能救回绝大多数。
  弱网下 300ms 不会造成明显等待，也不会把失败拖成用户可感知的卡顿。
- **为什么用协调器的 `clock` 而不是 `Task.sleep`**：单测里 `FakeSyncClock` 让重试瞬时完成，
  否则每个用例都要真等 300ms。
- **为什么 `applyPage` 仍保留**：重试成功时要用同一份合并逻辑，避免「重试路径」和「首次路径」
  两套代码各自演化（本仓库历史上已踩过多次）。
- **为什么发 `.baselineLoaded`**：App 需要把「曾经失败」的提示收起来；只在成功时清、
  失败时设，状态才是单向的。

### 2. App：状态与重试入口（`ConnectionModel+Live`、`ConversationState`）

- `ConversationState` 新增 `var historyLoadFailed = false`。
- `applyCoordinatorUpdate`：
  - `.baselineLoaded` → `historyLoadFailed = false` + 诊断「历史基线已加载」；
  - `.baselineFailed(reason)` → `historyLoadFailed = true` + 诊断「历史基线失败：\(reason)」。
- `ConnectionModel.retryHistoryLoad()`：有 coordinator 就 `await coordinator.retryBaseline()`，
  没有（纯 HTTP 兜底路径）就退回 `loadConversation`。

### 3. 会话页：可重试的一行（`ConversationView`）

在消息列表顶部（加载指示器之后、消息之前）加：

```
🕘 更早的历史没加载出来                重试
```

- **为什么放在列表顶部而不是 toast**：它描述的是「上面缺东西」，位置必须和缺失位置一致；
  toast 会飘走，用户再回来还是不知道上面为什么空。
- **为什么保留已显示的消息**：基线失败时 WS 快照可能已经补了一部分，重试是增量合并，
  清空重来会让用户丢掉正在读的内容。
- **空态文案**：`entries.isEmpty && !isLoadingConversation && isSwitchedToSession && !historyLoadFailed`
  才显示「开始对话」——失败时显示「开始对话」是在骗人。

### 4. 诊断

新增两条 `recordDiagnostic`（App）与协调器内的 emit 一一对应，保证 `diagnostics.log`
里能回答「这次打开会话，基线到底成没成功」。

## 测试计划

| # | 测试 | target | 断言 |
| --- | --- | --- | --- |
| T1 | 基线连续失败 | `SyncCoordinatorTests.testBaselineFailureAfterRetriesEmitsSignal` | 调用 2 次；收到 `.baselineFailed`；WS 消息仍能进来 |
| T2 | 第一次失败、第二次成功 | `testBaselineRetrySucceedsAndLoadsHistory` | 调用 2 次；收到 `.baselineLoaded` 且**没有** `.baselineFailed`；消息数 = 夹具 |
| T3 | 首次即成功 | `testBaselineSuccessEmitsLoadedOnce` | 调用 1 次；`.baselineLoaded` |
| T4 | 关闭基线 | `testBaselineSkippedWhenDisabled` | 调用 0 次；无基线类信号 |
| T5 | 手动重试 | `testRetryBaselineRecoversAfterFailure` | 失败后再成功；`.baselineLoaded`；消息合并进来 |
| U1 | 真机：弱网打开大会话 | 手工 | 顶部出现「更早的历史没加载出来 · 重试」，点重试后历史补齐 |
| U2 | 真机：正常网络打开 | 手工 | 不出现该提示，行为与之前一致 |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 重试把「打开会话」拖慢最多 ~300ms | 真机计时 | 改 `baselineRetryDelay` 或只重试 1 次 |
| 基线失败但快照其实很全，仍显示提示 | 真机正常网络走一遍 | 提示只在 `messages.count < 5` 时显示（一行改动） |
| 新增 enum case 破坏别处 switch | `swift test` + 编译 | — |

## 被否决的方案

| 方案 | 否决理由 | 依据 |
| --- | --- | --- |
| **只加 UI 提示，不改协调器** | 治标：用户每次都要手点，且失败依旧静默 | 抖动是常态，重试能自愈 |
| **基线失败 = 断开重连** | 重连风暴，且重连后仍可能失败 | 一次历史补拉不该升级成连接状态事件 |
| **自动无限重试** | 弱网下持续打服务器、耗电 | 有限重试 + 人工入口已经够 |
| **把上限从 24 提到 200 来「确保拿到历史」** | 页更大、更容易超时，方向相反 | 大页是问题的一部分，不是解法 |
| **什么都不做** | 历史缺失会被当成「消息丢了」，是本产品最伤信任的故障形态 | 用户已经遇到一次 |

## 未决问题

1. `baselineFailed` 是否也该在「重连后自动补拉」时触发一次？目前只在连接建立与手动重试时发。
   先观察真机频率再定。

## 验收记录（2026-12-02 12:35）

- 单测：`swift test --filter SyncCoordinatorTests` **26 条全绿**，其中新增 5 条：
  `testBaselineFailureAfterRetriesEmitsSignal`（T1）、`testBaselineRetrySucceedsAndLoadsHistory`（T2）、
  `testBaselineSuccessEmitsLoadedOnce`（T3）、`testBaselineSkippedWhenDisabled`（T4）、
  `testRetryBaselineRecoversAfterFailure`（T5）。
- 编译：`xcodebuild`（模拟器）BUILD SUCCEEDED。
- 静态：`./scripts/preflight.sh` **8/8 通过**（架构 0 违规、无新增未翻译）。
- 过程中发现并修掉：`ConversationView.swift` 因新增状态块涨到 640 行（app 阈值 600），
  把「列表顶部三态」抽成 `ConversationListHeader`（放入 `ConversationStatusViews.swift`）后回到 598 行。
- 真机 U1/U2 随 build 58 的 TestFlight 验证。
