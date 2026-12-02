import XCTest
@testable import DSHKit

final class SessionPageAndBackoffTests: XCTestCase {
    // 翻页游标：取页内最小事件序号（消息/步骤/标题都算）
    func testMinSequenceUsesSmallestRecord() throws {
        let page = DSHDecoding.page(fromValue: ["records": [
            ["type": "event", "event": ["type": "user/message", "seq": 30,
                                        "data": ["content": [["type": "text", "text": "b"]],
                                                 "source": ["kind": "user"]]]],
            ["type": "event", "event": ["type": "tool/call", "seq": 12,
                                        "data": ["turn": 1, "step": 1, "callId": "c",
                                                 "name": "bash", "arguments": "{}"]]],
            ["type": "event", "event": ["type": "user/message", "seq": 40,
                                        "data": ["content": [["type": "text", "text": "c"]],
                                                 "source": ["kind": "user"]]]]
        ], "hasMore": true])
        XCTAssertEqual(page.minSequence, 12)
    }

    func testMinSequenceNilForEmptyPage() {
        XCTAssertNil(DSHSessionPage(records: [], hasMore: false).minSequence)
    }

    // 退避：指数增长、封顶、至少 1 秒
    func testBackoffGrowsAndCaps() {
        let max: Duration = .seconds(15)
        XCTAssertEqual(SyncBackoff.delay(attempt: 0, max: max), .seconds(1))
        XCTAssertEqual(SyncBackoff.delay(attempt: 1, max: max), .seconds(1))
        XCTAssertEqual(SyncBackoff.delay(attempt: 2, max: max), .seconds(2))
        XCTAssertEqual(SyncBackoff.delay(attempt: 4, max: max), .seconds(8))
        XCTAssertEqual(SyncBackoff.delay(attempt: 9, max: max), .seconds(15))
    }
}
