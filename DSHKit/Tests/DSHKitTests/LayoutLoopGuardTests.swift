import XCTest
@testable import DSHKit

final class LayoutLoopGuardTests: XCTestCase {
    func testBelowLimitNeverReports() {
        var guardLoop = LayoutLoopGuard(limit: 480, window: 1.0)
        for i in 0..<100 {
            XCTAssertFalse(guardLoop.tick("row", now: Double(i) * 0.001))
        }
    }

    func testCrossingLimitReportsOnceThenStaysReported() {
        var guardLoop = LayoutLoopGuard(limit: 3, window: 1.0)
        var hits = 0
        for i in 0..<3 {
            if guardLoop.tick("row", now: Double(i) * 0.01) { hits += 1 }
        }
        XCTAssertEqual(hits, 0, "阈值内的 3 次不应报警")
        XCTAssertTrue(guardLoop.tick("row", now: 0.05), "第 4 次越界应报警")
        XCTAssertTrue(guardLoop.tick("row", now: 0.06), "同一窗口内仍返回 true")
        XCTAssertEqual(guardLoop.tick("row", now: 0.07), true)
        XCTAssertTrue(guardLoop.reported)
    }

    func testWindowExpiryResetsCount() {
        var guardLoop = LayoutLoopGuard(limit: 3, window: 1.0)
        for i in 0..<3 { _ = guardLoop.tick("row", now: Double(i) * 0.01) }
        XCTAssertTrue(guardLoop.tick("row", now: 0.05))
        // 窗口过期：计数归零，重新开始
        XCTAssertFalse(guardLoop.tick("row", now: 1.2))
        XCTAssertFalse(guardLoop.tick("row", now: 1.21))
    }

    func testNamesAreIndependent() {
        var guardLoop = LayoutLoopGuard(limit: 2, window: 1.0)
        _ = guardLoop.tick("a", now: 0)
        _ = guardLoop.tick("a", now: 0.01)
        _ = guardLoop.tick("a", now: 0.02) // a 超阈值
        XCTAssertFalse(guardLoop.tick("b", now: 0.03), "b 的计数应从零开始")
    }
}
