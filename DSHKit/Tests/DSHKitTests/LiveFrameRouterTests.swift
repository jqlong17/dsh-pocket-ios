import XCTest
@testable import DSHKit

final class LiveFrameRouterTests: XCTestCase {
    func testSnapshot() {
        XCTAssertEqual(LiveFrameRouter.kind(of: ["type": "snapshot", "records": []]), .snapshot)
    }

    func testMessageEvent() {
        let value: [String: Any] = ["event": ["type": "user/message",
                                             "data": ["kind": "user", "message": ["sequence": 1]]]]
        XCTAssertEqual(LiveFrameRouter.kind(of: value), .message)
    }

    func testSteerInbox() {
        let value: [String: Any] = ["event": ["type": "agent/inbox/spliced",
                                             "data": ["inserted": [["source": ["rpcId": "R1"]]]]]]
        XCTAssertEqual(LiveFrameRouter.kind(of: value), .steerInbox)
        XCTAssertEqual(LiveFrameRouter.steerInboxRpcIds(from: value["event"] as! [String: Any]), ["r1"])
    }

    func testProcessEvent() {
        let value: [String: Any] = ["event": ["type": "tool/call", "data": ["name": "bash"]]]
        XCTAssertEqual(LiveFrameRouter.kind(of: value), .event)
        let toolResultWithMessage: [String: Any] = [
            "event": [
                "type": "tool/result",
                "seq": 9,
                "data": ["callId": "c1", "message": ["content": [["type": "text", "text": "ok"]]]]
            ]
        ]
        XCTAssertEqual(LiveFrameRouter.kind(of: toolResultWithMessage), .event)
    }

    func testSessionDecodingIncludesOptionalLogPath() {
        let s = DSHDecoding.session(fromJSON: [
            "sessionId": "desktop:abc",
            "updatedAt": 1700000000,
            "running": false,
            "blank": false,
            "cwd": "/Users/demo/.gemini/antigravity/brain",
            "logPath": "/Users/demo/.gemini/antigravity/brain/abc/.system_generated/logs/transcript.jsonl",
            "projections": ["values": ["title": "Demo"]]
        ])
        XCTAssertEqual(s?.logPath, "/Users/demo/.gemini/antigravity/brain/abc/.system_generated/logs/transcript.jsonl")
    }

    func testUnknown() {
        XCTAssertEqual(LiveFrameRouter.kind(of: ["foo": 1]), .unknown)
    }

    func testSteerIdsIgnoreMalformed() {
        let event: [String: Any] = ["type": "agent/inbox/spliced", "data": ["inserted": "oops"]]
        XCTAssertTrue(LiveFrameRouter.steerInboxRpcIds(from: event).isEmpty)
    }

    func testDescribeUnknownFrame() {
        let value: [String: Any] = ["event": ["type": "weird", "data": ["source": ["kind": "system"]]]]
        let described = LiveFrameRouter.describe(value)
        XCTAssertEqual(described.type, "weird")
        XCTAssertEqual(described.sourceKind, "system")
    }
}
