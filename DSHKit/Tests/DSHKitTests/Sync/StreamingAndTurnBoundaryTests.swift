import XCTest
@testable import DSHKit

final class StreamingAndTurnBoundaryTests: XCTestCase {
    func testOpenFrameEnablesAssistantStream() {
        let frame = StreamFrames.openFrame(streamId: "st-1", sessionId: "s-1", maxMessages: 30)
        let payload = frame["payload"] as? [String: Any]
        let args = payload?["args"] as? [String: Any]
        let request = args?["request"] as? [String: Any]
        XCTAssertEqual(request?["assistantStream"] as? Bool, true)
    }

    func testCoordinatorUnwrapsMuxItemAssistantStreamFrames() async throws {
        let transport = MockSyncTransport()
        let coordinator = SessionSyncCoordinator(
            sessionId: "s1",
            transport: transport,
            config: SyncConfig(fetchHTTPBaseline: false),
            clock: FakeSyncClock(mode: .never)
        )
        let collected = LockedUpdates()
        let task = Task {
            for await update in coordinator.updates {
                collected.append(update)
            }
        }

        let startFrame: [String: Any] = [
            "type": "item",
            "streamId": "st-1",
            "value": [
                "type": "assistant-stream",
                "frame": ["type": "start", "attemptId": "att-1", "turn": 2, "step": 1]
            ]
        ]
        let deltaFrame: [String: Any] = [
            "type": "item",
            "streamId": "st-1",
            "value": [
                "type": "assistant-stream",
                "frame": [
                    "type": "chunk",
                    "attemptId": "att-1",
                    "index": 0,
                    "chunk": ["type": "text-delta", "index": 0, "text": "流式输出"]
                ]
            ]
        ]
        let endFrame: [String: Any] = [
            "type": "item",
            "streamId": "st-1",
            "value": [
                "type": "assistant-stream",
                "frame": ["type": "end", "attemptId": "att-1", "outcome": ["kind": "committed"]]
            ]
        ]

        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: startFrame))
        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: deltaFrame))
        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: endFrame))
        try? await Task.sleep(for: .milliseconds(30))
        await coordinator.stop()
        task.cancel()

        let updates = collected.snapshot()
        XCTAssertTrue(updates.contains(.assistantStreamStart(attemptId: "att-1", turn: 2)))
        XCTAssertTrue(updates.contains(.assistantDelta(attemptId: "att-1", text: "流式输出")))
        XCTAssertTrue(updates.contains(.assistantStreamEnd(attemptId: "att-1")))
    }

    func testSnapshotRestoresActiveAttemptStreamingText() async throws {
        let transport = MockSyncTransport()
        let coordinator = SessionSyncCoordinator(
            sessionId: "s1",
            transport: transport,
            config: SyncConfig(fetchHTTPBaseline: false),
            clock: FakeSyncClock(mode: .never)
        )
        let collected = LockedUpdates()
        let task = Task {
            for await update in coordinator.updates {
                collected.append(update)
            }
        }

        let snapshotFrame: [String: Any] = [
            "type": "item",
            "streamId": "st-1",
            "value": [
                "type": "snapshot",
                "records": [],
                "hasMore": false,
                "assistantStream": [
                    "revision": 3,
                    "activeAttempt": [
                        "attemptId": "att-9",
                        "turn": 4,
                        "stream": [
                            ["chunk": ["type": "text-delta", "index": 0, "text": "前半段"]],
                            ["chunk": ["type": "text-delta", "index": 0, "text": "+后半段"]]
                        ]
                    ]
                ]
            ]
        ]

        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: snapshotFrame))
        try? await Task.sleep(for: .milliseconds(30))
        await coordinator.stop()
        task.cancel()

        let updates = collected.snapshot()
        XCTAssertTrue(updates.contains(.assistantStreamStart(attemptId: "att-9", turn: 4)))
        XCTAssertTrue(updates.contains(.assistantDelta(attemptId: "att-9", text: "前半段+后半段")))
    }

    func testCompactModePreservesTurnBoundaryAndEmitsTurnEndOnReconnectSnapshot() async throws {
        let transport = MockSyncTransport()
        let coordinator = SessionSyncCoordinator(
            sessionId: "s1",
            transport: transport,
            config: SyncConfig(historyIncludesSteps: false, fetchHTTPBaseline: false),
            clock: FakeSyncClock(mode: .never)
        )
        let collected = LockedUpdates()
        let task = Task {
            for await update in coordinator.updates {
                collected.append(update)
            }
        }

        // 首次快照：回合 1 正在运行（只有 turn/start）
        let firstSnapshot: [String: Any] = [
            "type": "item",
            "streamId": "st-1",
            "value": [
                "type": "snapshot",
                "hasMore": false,
                "records": [
                    ["event": ["type": "turn/start", "seq": 10, "data": ["turn": 1]]]
                ]
            ]
        ]
        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: firstSnapshot))

        // 重连快照：补齐了助手消息 + turn/end（同时混入一个工具调用，精简模式应忽略工具调用但保留 turn/end）
        let reconnectSnapshot: [String: Any] = [
            "type": "item",
            "streamId": "st-2",
            "value": [
                "type": "snapshot",
                "hasMore": false,
                "records": [
                    ["event": ["type": "turn/start", "seq": 10, "data": ["turn": 1]]],
                    ["event": ["type": "tool/call", "seq": 11, "data": ["turn": 1, "callId": "c1", "name": "bash"]]],
                    ["event": ["type": "assistant/message", "seq": 12, "data": ["turn": 1, "message": ["content": [["type": "text", "text": "完成"]]]]]],
                    ["event": ["type": "turn/end", "seq": 13, "data": ["turn": 1]]]
                ]
            ]
        ]
        try await coordinator.handleFrame(JSONSerialization.data(withJSONObject: reconnectSnapshot))
        try? await Task.sleep(for: .milliseconds(30))
        await coordinator.stop()
        task.cancel()

        let updates = collected.snapshot()
        XCTAssertTrue(updates.contains(.step(.turnEnd(seq: 13, turn: 1, failure: nil))),
                      "重连快照在精简模式下必须补发新增的 turn/end")
        XCTAssertFalse(updates.contains(where: {
            if case .step(.toolCall) = $0 { return true }
            return false
        }), "精简模式仍应过滤普通工具调用")
    }
}

private final class LockedUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SessionUpdate] = []
    func append(_ u: SessionUpdate) { lock.withLock { items.append(u) } }
    func snapshot() -> [SessionUpdate] { lock.withLock { items } }
}
