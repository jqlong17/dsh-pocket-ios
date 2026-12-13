import XCTest
@testable import DSHKit

final class ConversationCachePolicyTests: XCTestCase {
    private func ref(_ id: String, _ minutesAgo: Double) -> CachedConversationRef {
        CachedConversationRef(id: id, lastOpenedAt: Date(timeIntervalSince1970: 1_000_000 - minutesAgo * 60))
    }

    func testDefaultLimitRetainsEightSessions() {
        XCTAssertEqual(ConversationCachePolicy.defaultLimit, 8)
        let eight = (1...8).map { ref("s\($0)", Double($0)) }
        XCTAssertEqual(ConversationCachePolicy.evictions(from: eight, keeping: []), [])
        let nine = (1...9).map { ref("s\($0)", Double($0)) }
        XCTAssertEqual(ConversationCachePolicy.evictions(from: nine, keeping: []), ["s9"])
    }

    func testUnderLimitKeepsEverything() {
        let refs = [ref("a", 1), ref("b", 2)]
        XCTAssertEqual(ConversationCachePolicy.evictions(from: refs, keeping: [], limit: 3), [])
    }

    func testOverLimitEvictsOldestFirst() {
        let refs = [ref("a", 1), ref("b", 5), ref("c", 3), ref("d", 2)]
        XCTAssertEqual(ConversationCachePolicy.evictions(from: refs, keeping: [], limit: 3), ["b"])
    }

    func testExactlyLimitEvictsNothing() {
        let refs = [ref("a", 1), ref("b", 2), ref("c", 3)]
        XCTAssertEqual(ConversationCachePolicy.evictions(from: refs, keeping: [], limit: 3), [])
    }

    func testPinnedNeverEvictedEvenIfOldest() {
        let refs = [ref("old", 99), ref("b", 2), ref("c", 3), ref("d", 4)]
        XCTAssertEqual(ConversationCachePolicy.evictions(from: refs, keeping: ["old"], limit: 3), ["d"])
    }

    func testPinnedReducesCandidatesButStillFits() {
        let refs = [ref("a", 1), ref("b", 2), ref("c", 3), ref("d", 4)]
        XCTAssertEqual(ConversationCachePolicy.evictions(from: refs, keeping: ["a", "b"], limit: 3), ["d"])
    }

    func testMemoryWarningEvictsAllNonPinned() {
        let refs = [ref("active", 1), ref("b", 2), ref("c", 3)]
        XCTAssertEqual(ConversationCachePolicy.evictionsOnMemoryWarning(from: refs, keeping: ["active"]), ["b", "c"])
    }
}

final class SessionOpenPolicyTests: XCTestCase {
    func testEmptyCacheNeedsBaseline() {
        XCTAssertTrue(SessionOpenPolicy.shouldFetchHTTPBaseline(cachedMessageCount: 0))
    }

    func testCachedMessagesSkipBaseline() {
        XCTAssertFalse(SessionOpenPolicy.shouldFetchHTTPBaseline(cachedMessageCount: 1))
        XCTAssertFalse(SessionOpenPolicy.shouldFetchHTTPBaseline(cachedMessageCount: 36))
    }
}
