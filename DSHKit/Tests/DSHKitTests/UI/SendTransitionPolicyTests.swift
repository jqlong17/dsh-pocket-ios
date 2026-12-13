import XCTest
@testable import DSHKit

final class SendTransitionPolicyTests: XCTestCase {
    func testEntryTransitionsAreMutuallyExclusiveAndIdempotent() {
        let initial = SendTransitionPolicy.EntryFlags()

        let held = SendTransitionPolicy.transition(initial, event: .holdOffline)
        XCTAssertEqual(held, .init(heldOffline: true, sendFailed: false, accepted: false))
        XCTAssertNil(SendTransitionPolicy.transition(held!, event: .holdOffline))

        let failed = SendTransitionPolicy.transition(held!, event: .markFailed)
        XCTAssertEqual(failed, .init(heldOffline: false, sendFailed: true, accepted: false))
        XCTAssertNil(SendTransitionPolicy.transition(failed!, event: .markFailed))

        let accepted = SendTransitionPolicy.transition(failed!, event: .markAccepted)
        XCTAssertEqual(accepted, .init(heldOffline: false, sendFailed: false, accepted: true))
        XCTAssertNil(SendTransitionPolicy.transition(accepted!, event: .markAccepted))
    }

    func testClearHeldOfflineOnlyMutatesWhenHeld() {
        let held = SendTransitionPolicy.EntryFlags(heldOffline: true)
        XCTAssertEqual(
            SendTransitionPolicy.transition(held, event: .clearHeldOffline),
            SendTransitionPolicy.EntryFlags(heldOffline: false)
        )
        XCTAssertNil(SendTransitionPolicy.transition(.init(sendFailed: true), event: .clearHeldOffline))
    }

    func testQuotedPrefixHandlesMultiLineText() {
        XCTAssertEqual(
            SendTransitionPolicy.quotedPrefix(for: "第一行\n第二行"),
            "> 第一行\n> 第二行\n\n"
        )
    }
}
