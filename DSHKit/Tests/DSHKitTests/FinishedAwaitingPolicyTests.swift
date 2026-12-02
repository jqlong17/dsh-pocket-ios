import XCTest
@testable import DSHKit

final class FinishedAwaitingPolicyTests: XCTestCase {
    func testClearsWhenSessionAdvanced() {
        XCTAssertTrue(FinishedAwaitingPolicy.shouldClear(markedUpdatedAt: 1_000_000,
                                                         latestUpdatedAt: 1_060_000))
    }

    func testKeepsWhenUnchanged() {
        XCTAssertFalse(FinishedAwaitingPolicy.shouldClear(markedUpdatedAt: 1_000_000,
                                                          latestUpdatedAt: 1_000_000))
    }

    func testKeepsWithinTolerance() {
        XCTAssertFalse(FinishedAwaitingPolicy.shouldClear(markedUpdatedAt: 1_000_000,
                                                          latestUpdatedAt: 1_000_500))
    }

    // 旧版本持久化的标记没有时间：不能证明成立，清掉
    func testClearsLegacyMarkerWithoutTimestamp() {
        XCTAssertTrue(FinishedAwaitingPolicy.shouldClear(markedUpdatedAt: 0,
                                                         latestUpdatedAt: 1_000_000))
    }

    func testKeepsWhenNoTimestampAtAll() {
        XCTAssertFalse(FinishedAwaitingPolicy.shouldClear(markedUpdatedAt: 0,
                                                          latestUpdatedAt: 0))
    }
}
