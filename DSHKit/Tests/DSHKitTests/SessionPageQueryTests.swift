import XCTest
@testable import DSHKit

final class SessionPageQueryTests: XCTestCase {
    func testIncludesAddressAndLimit() {
        let request = SessionPageQuery.request(sessionId: "session-1", maxMessages: 100)
        XCTAssertEqual((request["address"] as? [String: Any])?["sessionId"] as? String, "session-1")
        XCTAssertEqual((request["address"] as? [String: Any])?["kind"] as? String, "session")
        XCTAssertEqual(request["maxMessages"] as? Int, 100)
    }

    // 关键：必须带 turnWindow，否则工具密集的会话取不回可读历史（2026-12-02 真机）
    func testAlwaysCarriesTurnWindow() {
        let window = SessionPageQuery.request(sessionId: "s", maxMessages: 100)["turnWindow"] as? [String: Any]
        XCTAssertEqual(window?["minMessages"] as? Int, 50)
        XCTAssertEqual(window?["minTurns"] as? Int, 2)
    }

    // DSH 约束：minMessages 不能超过 maxMessages
    func testTurnWindowNeverExceedsPageLimit() {
        let window = SessionPageQuery.request(sessionId: "s", maxMessages: 10)["turnWindow"] as? [String: Any]
        XCTAssertEqual(window?["minMessages"] as? Int, 10)
    }

    func testCursorOnlyWhenRequested() {
        let plain = SessionPageQuery.request(sessionId: "s", maxMessages: 100)
        XCTAssertNil(plain["beforeSeq"])
        XCTAssertNil(plain["throughSeq"])

        let older = SessionPageQuery.request(sessionId: "s", maxMessages: 100, beforeSeq: 42)
        XCTAssertEqual(older["beforeSeq"] as? Int, 42)

        let through = SessionPageQuery.request(sessionId: "s", maxMessages: 100, throughSeq: 7)
        XCTAssertEqual(through["throughSeq"] as? Int, 7)
    }
}
