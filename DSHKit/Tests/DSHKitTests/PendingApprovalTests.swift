import XCTest
@testable import DSHKit

final class PendingApprovalTests: XCTestCase {
    // MARK: - 解码与本地化原因

    func testDecodeOfficialApprovalFrame() {
        let raw: [String: Any] = [
            "type": "waterfall",
            "event": "approval/request",
            "eventId": "ev-1",
            "agentId": "sess-1",
            "request": [
                "toolName": "write_file",
                "callId": "call-42",
                "reason": "Write to /tmp/report.md outside workspace",
                "displayReason": [
                    "en": "Allow writing outside workspace?",
                    "zh": "允许写入工作区外的目录吗？"
                ]
            ]
        ]
        let req = PendingApprovalRequest.decode(clientId: "client-a", eventId: "ev-1", raw: raw)
        XCTAssertNotNil(req)
        XCTAssertEqual(req?.id, "ev-1")
        XCTAssertEqual(req?.clientId, "client-a")
        XCTAssertEqual(req?.sessionId, "sess-1")
        XCTAssertEqual(req?.toolName, "write_file")
        XCTAssertEqual(req?.callId, "call-42")
        XCTAssertEqual(req?.resolvedReason(preferEnglish: false), "允许写入工作区外的目录吗？")
        XCTAssertEqual(req?.resolvedReason(preferEnglish: true), "Allow writing outside workspace?")
    }

    func testDecodeRejectsMissingToolNameOrIds() {
        let missingTool: [String: Any] = [
            "event": "approval/request",
            "agentId": "sess-1",
            "request": ["reason": "no tool"]
        ]
        XCTAssertNil(PendingApprovalRequest.decode(clientId: "c1", eventId: "e1", raw: missingTool))
        XCTAssertNil(PendingApprovalRequest.decode(clientId: "", eventId: "e1", raw: [
            "request": ["toolName": "bash"]
        ]))
        XCTAssertNil(PendingApprovalRequest.decode(clientId: "c1", eventId: "", raw: [
            "request": ["toolName": "bash"]
        ]))
    }

    func testResolvedReasonFallsBackToRawReasonAndZhPrefix() {
        let withZhHans = PendingApprovalRequest(
            clientId: "c1",
            eventId: "e1",
            sessionId: "s1",
            toolName: "bash",
            callId: nil,
            reason: "raw reason",
            displayReason: ["zh-Hans": "简体中文原因", "en": "English reason"]
        )
        XCTAssertEqual(withZhHans.resolvedReason(preferEnglish: false), "简体中文原因")
        XCTAssertEqual(withZhHans.resolvedReason(preferEnglish: true), "English reason")

        let onlyRaw = PendingApprovalRequest(
            clientId: "c1",
            eventId: "e2",
            sessionId: "s1",
            toolName: "bash",
            callId: nil,
            reason: "  raw fallback  ",
            displayReason: [:]
        )
        XCTAssertEqual(onlyRaw.resolvedReason(preferEnglish: false), "raw fallback")
        XCTAssertEqual(onlyRaw.resolvedReason(preferEnglish: true), "raw fallback")
    }

    func testApprovalDecisionWireValues() {
        XCTAssertEqual(ApprovalDecision.allowOnce.rawValue, "allowed-once")
        XCTAssertEqual(ApprovalDecision.reject.rawValue, "rejected")
    }

    // MARK: - 队列状态机

    func testQueueRoutesCurrentAndOtherSessions() {
        var queue = PendingApprovalQueue()
        let first = PendingApprovalRequest(
            clientId: "c1", eventId: "e1", sessionId: "sess-a",
            toolName: "write_file", callId: nil, reason: "r1", displayReason: [:]
        )
        let second = PendingApprovalRequest(
            clientId: "c1", eventId: "e2", sessionId: "sess-b",
            toolName: "bash", callId: nil, reason: "r2", displayReason: [:]
        )
        queue.enqueue(first)
        queue.enqueue(second)
        // 相同 eventId 入队不重复
        queue.enqueue(first)
        XCTAssertEqual(queue.items.count, 2)

        // 在会话 A：current 命中 A，otherSessionPending 命中 B
        XCTAssertEqual(queue.current(forSessionId: "sess-a")?.eventId, "e1")
        XCTAssertEqual(queue.otherSessionPending(excluding: "sess-a")?.eventId, "e2")

        // 在会话列表（visibleSessionId == nil）：current 为 nil，otherSessionPending 返回最早待批
        XCTAssertNil(queue.current(forSessionId: nil))
        XCTAssertEqual(queue.otherSessionPending(excluding: nil)?.eventId, "e1")

        // cancel 移除后立刻切到下一条
        let removed = queue.remove(eventId: "e1")
        XCTAssertEqual(removed?.eventId, "e1")
        XCTAssertNil(queue.current(forSessionId: "sess-a"))
        XCTAssertEqual(queue.otherSessionPending(excluding: "sess-a")?.eventId, "e2")
    }

    func testQueueResetForNewClientGenerationDropsStaleItemsOnly() {
        var queue = PendingApprovalQueue()
        queue.enqueue(PendingApprovalRequest(
            clientId: "old-client", eventId: "e-old", sessionId: "s1",
            toolName: "bash", callId: nil, reason: nil, displayReason: [:]
        ))
        queue.enqueue(PendingApprovalRequest(
            clientId: "new-client", eventId: "e-new", sessionId: "s1",
            toolName: "write_file", callId: nil, reason: nil, displayReason: [:]
        ))
        queue.resetForClientGeneration("new-client")
        XCTAssertEqual(queue.items.map(\.eventId), ["e-new"])
        XCTAssertEqual(queue.item(forEventId: "e-new")?.clientId, "new-client")
        XCTAssertNil(queue.item(forEventId: "e-old"))

        queue.clear()
        XCTAssertTrue(queue.items.isEmpty)
    }
}
