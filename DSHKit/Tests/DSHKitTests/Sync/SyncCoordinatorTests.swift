import XCTest
@testable import DSHKit

final class SyncCoordinatorTests: XCTestCase {
    private func messagesInFixture() throws -> [DSHMessage] {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        return page.records.compactMap { record -> DSHMessage? in
            if case .message(let message) = record { return message }
            return nil
        }
    }

    // S01：HTTP 基线失败，WS snapshot 仍能输出
    func testSnapshotFromWebSocketWhenHTTPFails() async throws {
        let connection = MockSyncConnection(frames: [try snapshotFrame(records: try pageRecordsFromFixture())])
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in throw SyncError.timeout })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("snapshot messages") { await coordinator.currentMessages().count >= 3 }
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.count, 3)
        await coordinator.stop()
    }

    // S02：snapshot 后事件增量追加，不重复
    func testEventsAfterSnapshot() async throws {
        let userEvent: [String: Any] = [
            "type": "user/message", "seq": 100,
            "data": ["content": [["type": "text", "text": "新消息"]],
                     "source": ["kind": "user", "rpcId": "RPC-X"]]
        ]
        let connection = MockSyncConnection(frames: [
            try snapshotFrame(records: try pageRecordsFromFixture()),
            try eventFrame(userEvent)
        ])
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in throw SyncError.timeout })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("new message") { await coordinator.currentMessages().contains { $0.text == "新消息" } }
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.filter { $0.text == "新消息" }.count, 1)
        XCTAssertEqual(messages.last?.sequence, 100)
        await coordinator.stop()
    }

    // S03：重复事件按 seq 去重
    func testDuplicateEventIsIdempotent() async throws {
        let event: [String: Any] = [
            "type": "user/message", "seq": 50,
            "data": ["content": [["type": "text", "text": "重复"]],
                     "source": ["kind": "user"]]
        ]
        let connection = MockSyncConnection()
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        try await coordinator.handleFrame(try eventFrame(event))
        try await coordinator.handleFrame(try eventFrame(event))
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.filter { $0.text == "重复" }.count, 1)
        await coordinator.stop()
    }

    // S04：HTTP 基线与 WS snapshot 同时存在时不重复
    func testHTTPAndWebSocketSnapshotDoNotDuplicate() async throws {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let connection = MockSyncConnection(frames: [try snapshotFrame(records: try pageRecordsFromFixture())])
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in page })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("messages") { await coordinator.currentMessages().count >= 3 }
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(Set(messages.map(\.sequence)).count, messages.count)
        await coordinator.stop()
    }

    // S10：seq 跳号触发补拉
    func testSequenceGapTriggersReload() async throws {
        let connection = MockSyncConnection()
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        var snapshotCalls = 0
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in
            snapshotCalls += 1
            return page
        })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("initial history") { await coordinator.currentMessages().isEmpty == false }
        let before = snapshotCalls
        let first: [String: Any] = ["type": "user/message", "seq": 1000,
                                    "data": ["content": [["type": "text", "text": "a"]], "source": ["kind": "user"]]]
        let gap: [String: Any] = ["type": "user/message", "seq": 1004,
                                  "data": ["content": [["type": "text", "text": "b"]], "source": ["kind": "user"]]]
        try await coordinator.handleFrame(try eventFrame(first))
        try await coordinator.handleFrame(try eventFrame(gap))
        await waitUntil("reload called") { snapshotCalls > before }
        await coordinator.stop()
    }

    // S11：消息按 seq 排序
    func testMessagesSortedBySequence() async throws {
        let connection = MockSyncConnection()
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        let later: [String: Any] = ["type": "user/message", "seq": 30,
                                    "data": ["content": [["type": "text", "text": "later"]], "source": ["kind": "user"]]]
        let earlier: [String: Any] = ["type": "user/message", "seq": 10,
                                      "data": ["content": [["type": "text", "text": "earlier"]], "source": ["kind": "user"]]]
        try await coordinator.handleFrame(try eventFrame(later))
        try await coordinator.handleFrame(try eventFrame(earlier))
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.map(\.text), ["earlier", "later"])
        await coordinator.stop()
    }

    // S20：连接成功状态
    func testConnectsAndReportsConnected() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("connected") { await coordinator.currentState() == .connected }
        await coordinator.stop()
    }

    // S21：生成中无帧，watchdog 触发重连
    func testWatchdogTriggersReconnect() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection(), MockSyncConnection()],
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let config = SyncConfig(watchdog: .milliseconds(40), baseBackoff: .milliseconds(1), maxBackoff: .milliseconds(5))
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: RealSyncClock())
        await coordinator.start()
        await coordinator.setExpectingActivity(true)
        await waitUntil("reconnect attempt") {
            if case .reconnecting = await coordinator.currentState() { return true }
            return false
        }
        await coordinator.stop()
    }

    // S22：打开失败时按退避重试
    func testBackoffWhenOpenFails() async throws {
        let clock = FakeSyncClock(mode: .never)
        let transport = MockSyncTransport(connections: [], openError: SyncError.closed,
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: clock)
        await coordinator.start()
        await waitUntil("backoff sleeps") { clock.sleeps.count >= 2 }
        XCTAssertGreaterThanOrEqual(transport.openCount, 2)
        await coordinator.stop()
    }

    // S23：重连成功后恢复数据
    func testReconnectRecoversAndDeliversSnapshot() async throws {
        let second = MockSyncConnection(frames: [try snapshotFrame(records: try pageRecordsFromFixture())])
        let transport = MockSyncTransport(connections: [MockSyncConnection(), second],
                                          snapshotPage: { _ in throw SyncError.timeout })
        let config = SyncConfig(watchdog: .milliseconds(40), baseBackoff: .milliseconds(1), maxBackoff: .milliseconds(5))
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: RealSyncClock())
        await coordinator.start()
        await coordinator.setExpectingActivity(true)
        await waitUntil("recovered messages") { await coordinator.currentMessages().count > 0 }
        await coordinator.stop()
    }

    // S24：手动重连
    func testManualReconnect() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection(), MockSyncConnection()],
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("connected") { await coordinator.currentState() == .connected }
        await coordinator.reconnect()
        await waitUntil("reopened") { transport.openCount >= 2 }
        await coordinator.stop()
    }

    // S42：空闲（非生成中）不触发看门狗
    func testIdleConnectionDoesNotReconnect() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection(), MockSyncConnection()],
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let config = SyncConfig(watchdog: .milliseconds(30), baseBackoff: .milliseconds(1), maxBackoff: .milliseconds(5))
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: RealSyncClock())
        await coordinator.start()
        await waitUntil("connected") { await coordinator.currentState() == .connected }
        try await Task.sleep(for: .milliseconds(120))
        let state = await coordinator.currentState()
        XCTAssertEqual(state, .connected)
        XCTAssertEqual(transport.openCount, 1)
        await coordinator.stop()
    }

    // S30：不同会话互不影响
    func testCoordinatorsAreIsolated() async throws {
        let transportA = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let transportB = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let a = SessionSyncCoordinator(sessionId: "A", transport: transportA, clock: FakeSyncClock(mode: .never))
        let b = SessionSyncCoordinator(sessionId: "B", transport: transportB, clock: FakeSyncClock(mode: .never))
        await a.start()
        let event: [String: Any] = ["type": "user/message", "seq": 1,
                                    "data": ["content": [["type": "text", "text": "A 的消息"]], "source": ["kind": "user"]]]
        try await a.handleFrame(try eventFrame(event))
        let bMessages = await b.currentMessages()
        XCTAssertTrue(bMessages.isEmpty)
        await a.stop()
    }

    // S31：stop 取消连接
    func testStopCancelsConnection() async throws {
        let connection = MockSyncConnection()
        let transport = MockSyncTransport(connections: [connection], snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("connected") { await coordinator.currentState() == .connected }
        await coordinator.stop()
        let state = await coordinator.currentState()
        XCTAssertEqual(state, .idle)
        XCTAssertTrue(connection.cancelled)
    }

    // S32：重启后保留历史，不重复全量拉取
    func testRestartKeepsHistoryWithoutRefetch() async throws {
        var fetches = 0
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let transport = MockSyncTransport(connections: [MockSyncConnection(), MockSyncConnection()],
                                          snapshotPage: { _ in
            fetches += 1
            return page
        })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("history") { await coordinator.currentMessages().count >= 3 }
        await coordinator.stop()
        XCTAssertEqual(fetches, 1)
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.count, 3)
    }

    // S40：loadOlder 合并更早消息
    func testLoadOlderMerges() async throws {
        let olderMessage: [String: Any] = ["type": "user/message", "seq": 1,
                                           "data": ["content": [["type": "text", "text": "更早"]], "source": ["kind": "user"]]]
        let olderPage = DSHDecoding.page(fromValue: ["records": [["event": olderMessage]], "hasMore": false])
        let initial = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in initial },
                                          olderPages: [olderPage])
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("initial history") { await coordinator.currentMessages().isEmpty == false }
        await coordinator.loadOlder()
        let calls = await coordinator.olderPageRequestCount()
        XCTAssertEqual(calls, 1)
        await coordinator.stop()
    }


    // DSHClient 作为 SyncTransport 的生产实现
    func testClientSyncTransportOpenFollowSendsOpenFrame() async throws {
        let ws = MockWebSocketTransport()
        let base = try XCTUnwrap(DSHURL.normalizedBase("http://192.168.1.10:3081"))
        let client = DSHClient(baseURL: base,
                               http: MockHTTPTransport { _ in .init(status: 200, body: Data(), headers: [:]) },
                               webSocket: ws)
        _ = try await client.openFollow(sessionId: "session-1", maxMessages: 30)
        let sent = try XCTUnwrap(ws.connection.sent.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "open")
        XCTAssertEqual(json["endpoint"] as? String, "session/follow")
    }

    func testClientSyncTransportPageDelegates() async throws {
        let payload = try JSONSerialization.data(withJSONObject: ["result": ["value": try fixtureJSON("session_page")]])
        let client = DSHClient(baseURL: try XCTUnwrap(DSHURL.normalizedBase("http://host:3081")),
                               http: MockHTTPTransport { _ in .init(status: 200, body: payload, headers: [:]) })
        let page = try await client.snapshotPage(sessionId: "s", maxMessages: 30)
        XCTAssertEqual(page.records.count, 10)
        let older = try await client.olderPage(sessionId: "s", beforeSeq: 1, maxMessages: 30)
        XCTAssertEqual(older.records.count, 10)
    }


    // 分页：olderPage 必须带 beforeSeq 游标（DSH SessionPageRequest.beforeSeq）
    func testOlderPageSendsBeforeSeqCursor() async throws {
        let fixture = try JSONSerialization.data(withJSONObject: ["result": ["value": try fixtureJSON("session_page")]])
        let transport = MockHTTPTransport { _ in .init(status: 200, body: fixture, headers: [:]) }
        let client = DSHClient(baseURL: try XCTUnwrap(DSHURL.normalizedBase("http://host:3081")), http: transport)
        _ = try await client.olderPage(sessionId: "s", beforeSeq: 42, maxMessages: 30)
        let request = try XCTUnwrap(transport.requests.last)
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let requestArgs = try XCTUnwrap((json["payload"] as? [String: Any])?["args"] as? [String: Any])
        let pageRequest = try XCTUnwrap(requestArgs["request"] as? [String: Any])
        XCTAssertEqual(pageRequest["beforeSeq"] as? Int, 42)
        XCTAssertEqual(pageRequest["maxMessages"] as? Int, 30)
    }

    // 分页：loadOlder 合并更早消息并更新 hasMore
    func testLoadOlderMergesOlderMessagesAndUpdatesHasMore() async throws {
        let initial = DSHDecoding.page(fromValue: ["records": [[
            "event": ["type": "user/message", "seq": 100,
                      "data": ["content": [["type": "text", "text": "新"]], "source": ["kind": "user"]]]
        ]], "hasMore": false])
        let older = DSHDecoding.page(fromValue: ["records": [[
            "event": ["type": "user/message", "seq": 50,
                      "data": ["content": [["type": "text", "text": "旧"]], "source": ["kind": "user"]]]
        ]], "hasMore": false])
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in initial },
                                          olderPages: [older])
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("initial") { await coordinator.currentMessages().count == 1 }
        await coordinator.loadOlder()
        await waitUntil("older merged") { await coordinator.currentMessages().count == 2 }
        let messages = await coordinator.currentMessages()
        XCTAssertEqual(messages.map(\.sequence), [50, 100])
        let hasMore = await coordinator.currentHasMoreOlder()
        // 新语义：判据是「这一页有没有真的取到更早的消息」，不是服务端 hasMore。
        // 取到了 ⇒ 还能继续往上翻（服务端字段实测不可靠，见 loadOlder 注释）。
        XCTAssertTrue(hasMore)
        await coordinator.stop()
    }

    // S41：无消息时 loadOlder 不请求
    func testLoadOlderWithoutMessagesDoesNothing() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in DSHSessionPage(records: [], hasMore: false) })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await coordinator.loadOlder()
        XCTAssertEqual(transport.olderPageCalls, 0)
        await coordinator.stop()
    }
}

// MARK: - HTTP 基线：重试与失败信号（2026-12-02）

/// 收集 `updates` 的容器。流本身是无限的，测试只能累积后断言。
private actor UpdateBox {
    private var items: [SessionUpdate] = []
    func add(_ item: SessionUpdate) { items.append(item) }
    func all() -> [SessionUpdate] { items }
}

/// 可切换「这次是否失败」的开关，用于「失败后手动重试」。
private final class FailSwitch: @unchecked Sendable {
    var shouldFail = true
}

extension SyncCoordinatorTests {
    /// 把协调者的 updates 收到一个盒子里，返回（盒子, 任务）。
    private func collectUpdates(_ coordinator: SessionSyncCoordinator) -> (UpdateBox, Task<Void, Never>) {
        let box = UpdateBox()
        let task = Task { for await update in coordinator.updates { await box.add(update) } }
        return (box, task)
    }

    private func hasBaselineFailure(_ updates: [SessionUpdate]) -> Bool {
        updates.contains { if case .baselineFailed = $0 { return true } else { return false } }
    }

    // T1：基线连续失败 → 调 2 次、发 baselineFailed，且 WS 消息仍可用
    func testBaselineFailureAfterRetriesEmitsSignal() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in throw SyncError.timeout })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        let (box, task) = collectUpdates(coordinator)
        await coordinator.start()
        await waitUntil("baseline failed") { let all = await box.all(); return self.hasBaselineFailure(all) }
        XCTAssertEqual(transport.snapshotPageCalls, 2, "失败后应重试一次（共 2 次）")

        // 基线失败不等于实时流坏掉：后续事件必须照常进来。
        let event: [String: Any] = ["type": "user/message", "seq": 7,
                                    "data": ["content": [["type": "text", "text": "仍然可用"]],
                                             "source": ["kind": "user"]]]
        try await coordinator.handleFrame(try eventFrame(event))
        await waitUntil("live message") { await coordinator.currentMessages().contains { $0.text == "仍然可用" } }
        await coordinator.stop()
        task.cancel()
    }

    // T2：第一次失败、第二次成功 → 有 baselineLoaded、没有 baselineFailed，历史已合并
    func testBaselineRetrySucceedsAndLoadsHistory() async throws {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let transport = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { call in
            if call == 1 { throw SyncError.timeout }
            return page
        })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        let (box, task) = collectUpdates(coordinator)
        await coordinator.start()
        await waitUntil("baseline loaded") { await box.all().contains { $0 == .baselineLoaded } }
        XCTAssertEqual(transport.snapshotPageCalls, 2)
        let afterRetry = await box.all()
        XCTAssertFalse(hasBaselineFailure(afterRetry), "重试成功后不应再报失败")
        let loaded = await coordinator.currentMessages()
        XCTAssertGreaterThanOrEqual(loaded.count, 3)
        await coordinator.stop()
        task.cancel()
    }

    // T3：首次即成功 → 只调 1 次
    func testBaselineSuccessEmitsLoadedOnce() async throws {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let transport = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { _ in page })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        let (box, task) = collectUpdates(coordinator)
        await coordinator.start()
        await waitUntil("baseline loaded") { await box.all().contains { $0 == .baselineLoaded } }
        XCTAssertEqual(transport.snapshotPageCalls, 1)
        let current = await box.all()
        XCTAssertFalse(hasBaselineFailure(current))
        await coordinator.stop()
        task.cancel()
    }

    // T4：关闭基线（已有缓存的会话）→ 一次都不该请求
    func testBaselineSkippedWhenDisabled() async throws {
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in throw SyncError.timeout })
        let config = SyncConfig(fetchHTTPBaseline: false)
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: FakeSyncClock(mode: .never))
        let (box, task) = collectUpdates(coordinator)
        await coordinator.start()
        await waitUntil("connected") { await coordinator.currentState() == .connected }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(transport.snapshotPageCalls, 0)
        let updates = await box.all()
        XCTAssertFalse(updates.contains { $0 == .baselineLoaded })
        XCTAssertFalse(hasBaselineFailure(updates))
        await coordinator.stop()
        task.cancel()
    }

    // T5：失败后手动重试 → 补上历史并清除失败态
    func testRetryBaselineRecoversAfterFailure() async throws {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let flag = FailSwitch()
        let transport = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { _ in
            if flag.shouldFail { throw SyncError.timeout }
            return page
        })
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 clock: FakeSyncClock(mode: .never))
        let (box, task) = collectUpdates(coordinator)
        await coordinator.start()
        await waitUntil("baseline failed") { let all = await box.all(); return self.hasBaselineFailure(all) }

        flag.shouldFail = false
        await coordinator.retryBaseline()
        await waitUntil("history recovered") { await coordinator.currentMessages().count >= 3 }
        await waitUntil("baseline loaded") { await box.all().contains { $0 == .baselineLoaded } }
        await coordinator.stop()
        task.cancel()
    }
}

extension SyncCoordinatorTests {
    // 更早一页必须用「历史页大小」，不是旧的 10 条——
    // 10 条消息在工具密集的会话里可能一条可见内容都没有（2026-12-02）。
    func testOlderPageUsesHistoryPageSize() async throws {
        let page = DSHDecoding.page(fromValue: try fixtureJSON("session_page"))
        let transport = MockSyncTransport(connections: [MockSyncConnection()], snapshotPage: { _ in page })
        let config = SyncConfig(historyPageSize: 100)
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("history") { await coordinator.currentMessages().count >= 3 }
        await coordinator.loadOlder()
        XCTAssertEqual(transport.lastOlderPageMaxMessages, 100)
        await coordinator.stop()
    }
}

extension SyncCoordinatorTests {
    private func page(_ records: [[String: Any]], hasMore: Bool = false) -> DSHSessionPage {
        DSHDecoding.page(fromValue: ["records": records, "hasMore": hasMore])
    }

    private func toolCallRecord(seq: Int, name: String) -> [String: Any] {
        ["type": "event",
         "event": ["type": "tool/call", "seq": seq,
                   "data": ["turn": 1, "step": 1, "callId": "c\(seq)", "name": name,
                            "arguments": "{}"]]]
    }

    private func userRecord(seq: Int, text: String) -> [String: Any] {
        ["type": "event",
         "event": ["type": "user/message", "seq": seq,
                   "data": ["content": [["type": "text", "text": text]],
                            "source": ["kind": "user"]]]]
    }

    // 精简模式：历史里的工具步骤不保留（不上屏、不占内存），消息照常
    func testCompactBaselineSkipsToolSteps() async throws {
        let records = [toolCallRecord(seq: 10, name: "bash"), userRecord(seq: 11, text: "你好")]
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in self.page(records) })
        let config = SyncConfig(historyIncludesSteps: false)
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("message") { await coordinator.currentMessages().count == 1 }
        let steps = await coordinator.currentSteps()
        XCTAssertTrue(steps.isEmpty, "精简模式不该保留工具步骤")
        await coordinator.stop()
    }

    // 但问答调用必须留下：它是需要用户操作的卡片，不是「过程」
    func testCompactBaselineKeepsQuestionCalls() async throws {
        let records = [toolCallRecord(seq: 10, name: "ask_user_question"),
                       userRecord(seq: 11, text: "你好")]
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in self.page(records) })
        let config = SyncConfig(historyIncludesSteps: false)
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("question step") { await coordinator.currentSteps().count == 1 }
        await coordinator.stop()
    }

    // 完整模式：步骤照常保留
    func testFullModeKeepsToolSteps() async throws {
        let records = [toolCallRecord(seq: 10, name: "bash"), userRecord(seq: 11, text: "你好")]
        let transport = MockSyncTransport(connections: [MockSyncConnection()],
                                          snapshotPage: { _ in self.page(records) })
        let config = SyncConfig(historyIncludesSteps: true)
        let coordinator = SessionSyncCoordinator(sessionId: "s", transport: transport,
                                                 config: config, clock: FakeSyncClock(mode: .never))
        await coordinator.start()
        await waitUntil("steps") { await coordinator.currentSteps().count == 1 }
        await coordinator.stop()
    }
}
