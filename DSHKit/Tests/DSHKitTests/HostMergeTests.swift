import XCTest
@testable import DSHKit

final class HostMergeTests: XCTestCase {
    func testNoDuplicates() {
        XCTAssertTrue(HostMerge.duplicateGroups(keys: ["mac", nil, "aliyun"]).isEmpty)
    }

    func testFindsDuplicateMachine() {
        let groups = HostMerge.duplicateGroups(keys: ["mac", "aliyun", "mac"])
        XCTAssertEqual(groups, [[0, 2]])
    }

    func testNilMachinesAreNeverMerged() {
        XCTAssertTrue(HostMerge.duplicateGroups(keys: [nil, nil, ""]).isEmpty)
    }

    func testKeeperPrefersCurrent() {
        let keeper = HostMerge.keeper(in: [0, 2], currentIndex: 2, lastUsedAt: [10, 0, 5])
        XCTAssertEqual(keeper, 2)
    }

    func testKeeperFallsBackToMostRecent() {
        let keeper = HostMerge.keeper(in: [0, 2], currentIndex: nil, lastUsedAt: [10, 0, 99])
        XCTAssertEqual(keeper, 2)
    }
}
