import Foundation

/// 每个会话唯一的同步真相源：HTTP 基线 + WebSocket 增量 + 看门狗 + 重连 + 分页（模块 02）。
///
/// 设计要点：
/// - 按会话隔离（一个 coordinator 对应一个 sessionId），事件只进自己的状态；
/// - 事件按 seq 去重并检测跳号（跳号时补拉 HTTP 历史）；
/// - 连接失败指数退避重连；生成中无帧由 watchdog 主动断开；
/// - 对外只暴露 `updates`（AsyncStream），视图/store 不直接接触传输。
public actor SessionSyncCoordinator {
    public nonisolated let sessionId: String
    public nonisolated let updates: AsyncStream<SessionUpdate>

    private let transport: SyncTransport
    private let config: SyncConfig
    private let clock: SyncClock
    private let continuation: AsyncStream<SessionUpdate>.Continuation

    private var loopTask: Task<Void, Never>?
    private var connection: DSHWebSocketConnection?
    private var seenSeqs: Set<Int> = []
    private var messages: [DSHMessage] = []
    private var steps: [DSHStepEvent] = []
    private var emittedSnapshot = false
    private var lastSeq: Int?
    private var state: SyncConnectionState = .idle
    private var reconnectRequested = false
    /// 仅"本轮生成中"才启用看门狗：空闲会话不主动重连。
    private var expectingActivity = false
    private var olderPageRequests = 0
    private var hasMoreOlder = false

    public init(sessionId: String,
                transport: SyncTransport,
                config: SyncConfig = .default,
                clock: SyncClock = RealSyncClock()) {
        self.sessionId = sessionId
        self.transport = transport
        self.config = config
        self.clock = clock
        var continuation: AsyncStream<SessionUpdate>.Continuation!
        self.updates = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        self.continuation = continuation
    }

    // MARK: - Public API

    public func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
        connection?.cancel()
        connection = nil
        setState(.idle)
        continuation.finish()
    }

    /// 手动重连（UI「重连」按钮）。
    public func reconnect() {
        reconnectRequested = true
        connection?.cancel()
        connection = nil
    }

    /// 一次上滑取多少条消息（含用户消息与助手回复）。
    public static let olderPageSize = 100

    public func loadOlder() async {
        guard let oldest = messages.map(\.sequence).min() else { return }
        olderPageRequests += 1
        let before = messages.count
        var cursor = oldest
        var pages = 0

        // 一页「消息」可能全是工具调用（没有气泡）。只翻一页就判定到底，
        // 表现就是「上滑加载不出历史」（2026-12-02 真机）。
        // 所以：一直翻到出现新的可见消息，或页数用完，或真的到底。
        while pages < Self.olderPageBudget, messages.count == before {
            do {
                let page = try await transport.olderPage(sessionId: sessionId,
                                                         beforeSeq: cursor,
                                                         maxMessages: config.historyPageSize)
                mergePage(page)
                pages += 1
                guard let next = page.minSequence, next < cursor, page.hasMore else { break }
                cursor = next
            } catch {
                // 分页失败不改变连接状态，等待下一次触发。
                emit(.hasMore(true))
                return
            }
        }

        hasMoreOlder = messages.count > before
        emit(.messages(messages.sorted { $0.sequence < $1.sequence }))
        emit(.hasMore(hasMoreOlder))
    }

    /// App 在收到 turn/start（或发送确认）时置 true，turn/end 时置 false。
    public func setExpectingActivity(_ value: Bool) {
        expectingActivity = value
    }

    public func currentState() -> SyncConnectionState { state }
    public func currentMessages() -> [DSHMessage] { messages }
    public func currentSteps() -> [DSHStepEvent] { steps }
    public func olderPageRequestCount() -> Int { olderPageRequests }
    public func currentHasMoreOlder() -> Bool { hasMoreOlder }

    // MARK: - Loop

    private func runLoop() async {
        var attempt = 0
        while !Task.isCancelled {
            reconnectRequested = false
            setState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))
            do {
                let connection = try await transport.openFollow(sessionId: sessionId,
                                                                maxMessages: config.maxMessages)
                self.connection = connection
                setState(.connected)
                attempt = 0
                // HTTP 基线：历史的主要来源。失败后重试一次，仍失败要发信号（不再静默）。
                // **不阻塞接收循环**：基线可能要翻几页、失败还要重试，
                // 同步等它会让实时帧（正在生成的回复）被推迟——基线在后台补即可。
                // 已有缓存的会话不再走这一趟：少一次整页拉取，WS 快照足够补齐。
                if config.fetchHTTPBaseline {
                    Task { [weak self] in
                        await self?.loadBaseline(emitSnapshotOnSuccess: !(self?.emittedSnapshot ?? false))
                    }
                }
                try await receiveLoop(connection)
            } catch {
                connection?.cancel()
                connection = nil
                guard !Task.isCancelled else { break }
                attempt += 1
                setState(.reconnecting(attempt: attempt))
                let delay = backoffDelay(attempt: attempt)
                try? await clock.sleep(delay)
            }
        }
        setState(.disconnected(reason: nil))
    }

    private func backoffDelay(attempt: Int) -> Duration {
        SyncBackoff.delay(attempt: attempt, max: config.maxBackoff)
    }

    // MARK: - HTTP 基线

    /// 基线重试次数（首次 + 1 次重试）。真机失败多是一次握手/隧道抖动，再给一次机会能救回绝大多数；
    /// 不无限重试：弱网下会持续打服务器，而且用户还有手动的「重试」入口。
    private static let baselineRetries = 2
    /// 基线一次取到「至少这么多条可见消息」才算够一屏（工具调用不计数）。
    private static let baselineVisibleTarget = 20
    /// 基线最多连续取几页，防止弱网下无限翻。
    private static let baselinePageBudget = 3
    /// 上滑一次最多连续翻几页去找「新的可见消息」。
    private static let olderPageBudget = 3
    /// 两次尝试之间的间隔。用协调器的 `clock` 而不是 `Task.sleep`，单测里才能瞬时完成。
    private static let baselineRetryDelay: Duration = .milliseconds(300)

    /// 拉 HTTP 历史基线。失败会重试；**最终失败必须发信号**。
    ///
    /// 为什么不能像以前那样 `try?` 吞掉：基线是历史的主要来源，WS 快照只覆盖连上后的尾部。
    /// 静默失败的表现是「打开会话只剩最后一条消息、没有任何提示」（2026-12-02 真机反馈），
    /// 用户会以为历史丢了——这是本产品最伤信任的一类故障。
    private func loadBaseline(emitSnapshotOnSuccess: Bool) async {
        var lastError: Error?
        var fetched = 0
        var hasMore = false
        var cursor: Int?

        // 第一页失败重试；后续页失败就停——已经取到的历史仍然是有效的。
        for pageIndex in 1...Self.baselinePageBudget {
            do {
                let page: DSHSessionPage
                if let cursor {
                    page = try await transport.olderPage(sessionId: sessionId,
                                                         beforeSeq: cursor,
                                                         maxMessages: config.historyPageSize)
                } else {
                    page = try await transport.snapshotPage(sessionId: sessionId,
                                                            maxMessages: config.historyPageSize)
                }
                mergePage(page)
                fetched += 1
                hasMore = page.hasMore
                if !page.hasMore { break }
                // 工具密集的轮次会占满一页「消息」却不产生可见气泡，
                // 所以判据是**可见消息**够不够一屏，不是页数。
                if messages.count >= Self.baselineVisibleTarget { break }
                guard pageIndex < Self.baselinePageBudget else { break }
                guard let oldest = page.minSequence, oldest < (cursor ?? Int.max) else { break }
                cursor = oldest
            } catch {
                lastError = error
                // 后续页失败就停：已经取到的历史仍然有效。第一页最多尝试 baselineRetries 次。
                if fetched > 0 { break }
                guard pageIndex < Self.baselineRetries else { break }
                try? await clock.sleep(Self.baselineRetryDelay)
            }
        }

        guard fetched > 0 else {
            emit(.baselineFailed(reason: String(describing: lastError ?? SyncError.timeout)))
            return
        }
        let sorted = messages.sorted { $0.sequence < $1.sequence }
        if emitSnapshotOnSuccess, !emittedSnapshot {
            emittedSnapshot = true
            hasMoreOlder = hasMore
            emit(.snapshot(messages: sorted, steps: steps, hasMore: hasMore))
        } else {
            emit(.messages(sorted))
        }
        emit(.baselineLoaded)
    }

    /// 用户点「重试」时调用：只补历史，不重连、不清空已经显示的消息。
    public func retryBaseline() async {
        await loadBaseline(emitSnapshotOnSuccess: true)
    }

    private func receiveLoop(_ connection: DSHWebSocketConnection) async throws {
        while !Task.isCancelled {
            let data: Data
            if expectingActivity {
                data = try await withTimeout(config.watchdog) {
                    try await connection.receive()
                }
            } else {
                data = try await connection.receive()
            }
            try? await handleFrame(data)
        }
    }

    private func withTimeout(_ duration: Duration, _ operation: @escaping () async throws -> Data) async throws -> Data {
        let clock = self.clock
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await clock.timeout(duration)
                throw SyncError.timeout
            }
            guard let first = try await group.next() else { throw SyncError.closed }
            group.cancelAll()
            return first
        }
    }

    // MARK: - Frames

    func handleFrame(_ data: Data) async throws {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let value = (json["value"] as? [String: Any]) ?? json
        if let frame = DSHDecoding.streamFrame(fromJSON: value) {
            switch frame {
            case .start(let attemptId, let turn, _):
                emit(.assistantStreamStart(attemptId: attemptId, turn: turn))
            case .textDelta(let attemptId, _, let text):
                if !text.isEmpty {
                    emit(.assistantDelta(attemptId: attemptId, text: text))
                }
            case .end(let attemptId, _):
                emit(.assistantStreamEnd(attemptId: attemptId))
            case .other:
                break
            }
            return
        }
        if value["type"] as? String == "snapshot" {
            let records = value["records"] as? [[String: Any]] ?? []
            let page = DSHDecoding.page(fromValue: ["records": records,
                                                   "hasMore": value["hasMore"] as? Bool ?? false])
            applyPage(page, emitSnapshot: !emittedSnapshot)
            if let active = DSHDecoding.activeAttemptSnapshot(fromSnapshotValue: value) {
                emit(.assistantStreamStart(attemptId: active.attemptId, turn: active.turn))
                if !active.text.isEmpty {
                    emit(.assistantDelta(attemptId: active.attemptId, text: active.text))
                }
            }
            return
        }
        guard let event = value["event"] as? [String: Any] else { return }
        try applyEvent(event)
    }

    /// 只合并，不发射——连续取多页时用，最后统一发一次快照，避免中途的半截列表。
    @discardableResult
    private func mergePage(_ page: DSHSessionPage) -> [DSHStepEvent] {
        var addedSteps: [DSHStepEvent] = []
        for record in page.records {
            switch record {
            case .message(let message): mergeMessage(message)
            case .step(let step):
                // 精简模式不保留过程步骤；问答调用与回合边界（turn/start, turn/end）必须保留。
                guard config.historyIncludesSteps || step.isQuestionCall || step.isTurnBoundary else { continue }
                if mergeStep(step) {
                    addedSteps.append(step)
                }
            case .title(let seq, let title): emit(.title(seq: seq, title: title))
            case .unknown: break
            }
        }
        return addedSteps
    }

    private func applyPage(_ page: DSHSessionPage, emitSnapshot: Bool) {
        let addedSteps = mergePage(page)
        if emitSnapshot {
            emittedSnapshot = true
            hasMoreOlder = page.hasMore
            emit(.snapshot(messages: messages.sorted { $0.sequence < $1.sequence },
                           steps: steps,
                           hasMore: page.hasMore))
        } else {
            emit(.messages(messages.sorted { $0.sequence < $1.sequence }))
            // 补拉历史或重连快照必须按序补发新增的回合边界/步骤，避免吞掉 turn/end 导致永久卡在生成中。
            for step in addedSteps.sorted(by: { $0.sortSeq < $1.sortSeq }) {
                emit(.step(step))
            }
        }
    }

    private func applyEvent(_ event: [String: Any]) throws {
        guard let seq = (event["seq"] as? NSNumber)?.intValue else { return }
        if seenSeqs.contains(seq) { return }                       // 幂等
        if let lastSeq, seq > lastSeq + 1 {
            // 跳号：补拉历史（一次），避免丢事件。
            Task { [weak self] in await self?.reloadHistory() }
        }
        seenSeqs.insert(seq)
        lastSeq = max(lastSeq ?? seq, seq)

        if let message = DSHDecoding.message(fromEvent: event) {
            mergeMessage(message)
            emit(.messages([message]))
            return
        }
        if let step = DSHDecoding.stepEvent(fromEvent: event) {
            mergeStep(step)
            emit(.step(step))
            return
        }
        if event["type"] as? String == "session/title",
           let data = event["data"] as? [String: Any],
           let title = data["title"] as? String {
            emit(.title(seq: seq, title: title))
        }
    }

    private func reloadHistory() async {
        guard emittedSnapshot else { return }
        if let page = try? await transport.snapshotPage(sessionId: sessionId,
                                                        maxMessages: config.maxMessages) {
            applyPage(page, emitSnapshot: false)
        }
    }

    private func mergeMessage(_ message: DSHMessage) {
        if let index = messages.firstIndex(where: { $0.sequence == message.sequence }) {
            messages[index] = message
        } else {
            messages.append(message)
            messages.sort { $0.sequence < $1.sequence }
        }
    }

    @discardableResult
    private func mergeStep(_ step: DSHStepEvent) -> Bool {
        let seq = step.sequence
        guard !steps.contains(where: { $0.sortSeq == seq && $0.tag == step.tag }) else { return false }
        steps.append(step)
        return true
    }

    private func setState(_ newState: SyncConnectionState) {
        state = newState
        emit(.connection(newState))
    }

    private func emit(_ update: SessionUpdate) {
        continuation.yield(update)
    }
}
