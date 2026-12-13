import XCTest
@testable import DSHKit

final class TurnLifecyclePolicyTests: XCTestCase {
    func testTurnStartBlockedWhenTurnAlreadyEndedOrSupersededByLaterTurnEnd() {
        XCTAssertTrue(TurnLifecyclePolicy.shouldActivateTurn(
            sequence: 10, turn: 2, endedTurns: [1], turnEndSequences: [8]
        ))
        XCTAssertFalse(TurnLifecyclePolicy.shouldActivateTurn(
            sequence: 10, turn: 2, endedTurns: [1, 2], turnEndSequences: [8]
        ))
        XCTAssertFalse(TurnLifecyclePolicy.shouldActivateTurn(
            sequence: 10, turn: 2, endedTurns: [], turnEndSequences: [15]
        ))
    }

    func testTimelineDiffReconfiguresOnlyChangedStreamingRow() {
        let oldIDs = ["stream-1", "msg-2", "msg-1"]
        let oldDigests = ["stream-1": 100, "msg-2": 200, "msg-1": 300]
        let diff = TurnLifecyclePolicy.diffTimeline(
            oldIDs: oldIDs,
            oldDigests: oldDigests,
            newRows: [("stream-1", 101), ("msg-2", 200), ("msg-1", 300)]
        )
        XCTAssertFalse(diff.structureChanged)
        XCTAssertEqual(diff.reconfiguredIDs, ["stream-1"])
        XCTAssertTrue(diff.needsApply)
    }

    func testTimelineDiffNoOpWhenIdentical() {
        let oldIDs = ["msg-2", "msg-1"]
        let oldDigests = ["msg-2": 200, "msg-1": 300]
        let diff = TurnLifecyclePolicy.diffTimeline(
            oldIDs: oldIDs,
            oldDigests: oldDigests,
            newRows: [("msg-2", 200), ("msg-1", 300)]
        )
        XCTAssertFalse(diff.needsApply)
    }
}
