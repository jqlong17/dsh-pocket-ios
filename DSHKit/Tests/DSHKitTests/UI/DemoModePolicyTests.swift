import XCTest
@testable import DSHKit

final class DemoModePolicyTests: XCTestCase {
    func testCanSendRequiresContentSessionAndIdle() {
        XCTAssertTrue(DemoModePolicy.canSend(trimmedText: "hello", imageCount: 0, hasSelectedSession: true, isSending: false))
        XCTAssertTrue(DemoModePolicy.canSend(trimmedText: "", imageCount: 1, hasSelectedSession: true, isSending: false))
        XCTAssertFalse(DemoModePolicy.canSend(trimmedText: "", imageCount: 0, hasSelectedSession: true, isSending: false))
        XCTAssertFalse(DemoModePolicy.canSend(trimmedText: "hello", imageCount: 0, hasSelectedSession: false, isSending: false))
        XCTAssertFalse(DemoModePolicy.canSend(trimmedText: "hello", imageCount: 0, hasSelectedSession: true, isSending: true))
    }

    func testDemoHostsContainTwoDistinctMachines() {
        XCTAssertEqual(DemoModePolicy.demoHosts.count, 2)
        XCTAssertEqual(DemoModePolicy.demoHosts[0].addresses.count, 3)
        XCTAssertEqual(DemoModePolicy.demoHosts[1].addresses.count, 1)
    }

    func testStressSessionCwdPattern() {
        XCTAssertEqual(DemoModePolicy.stressSessionCwd(at: 0), "~/projects/stress")
        XCTAssertEqual(DemoModePolicy.stressSessionCwd(at: 1), "~/projects/other")
        XCTAssertEqual(DemoModePolicy.stressSessionCwd(at: 7), "~/projects/stress")
    }
}
