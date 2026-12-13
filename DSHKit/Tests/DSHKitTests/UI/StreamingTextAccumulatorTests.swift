import XCTest
@testable import DSHKit

final class StreamingTextAccumulatorTests: XCTestCase {
    func testBasicStartAppendAndEndLifecycle() {
        var acc = StreamingTextAccumulator()
        XCTAssertFalse(acc.isActive)

        acc.begin(attemptId: "a1", turn: 3)
        XCTAssertEqual(acc.attemptId, "a1")
        XCTAssertEqual(acc.turn, 3)
        XCTAssertFalse(acc.isActive)

        XCTAssertTrue(acc.append(attemptId: "a1", delta: "你好"))
        XCTAssertTrue(acc.append(attemptId: "a1", delta: "，世界"))
        XCTAssertTrue(acc.isActive)
        XCTAssertEqual(acc.text, "你好，世界")

        // 不匹配的 attemptId end 不应清空当前流
        XCTAssertFalse(acc.end(attemptId: "a0"))
        XCTAssertEqual(acc.text, "你好，世界")

        // 匹配的 end 应清空
        XCTAssertTrue(acc.end(attemptId: "a1"))
        XCTAssertFalse(acc.isActive)
        XCTAssertEqual(acc.text, "")
        XCTAssertNil(acc.attemptId)
    }

    func testNewAttemptDeltaReplacesStaleBufferWithoutMixing() {
        var acc = StreamingTextAccumulator()
        acc.begin(attemptId: "a1", turn: 1)
        acc.append(attemptId: "a1", delta: "旧段落")
        acc.append(attemptId: "a2", delta: "新段落")
        XCTAssertEqual(acc.attemptId, "a2")
        XCTAssertEqual(acc.text, "新段落")
    }

    func testEmptyDeltaIsIgnored() {
        var acc = StreamingTextAccumulator()
        acc.begin(attemptId: "a1", turn: 1)
        XCTAssertFalse(acc.append(attemptId: "a1", delta: ""))
        XCTAssertFalse(acc.isActive)
    }
}
