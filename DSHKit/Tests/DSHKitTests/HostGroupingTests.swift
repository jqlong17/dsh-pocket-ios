import XCTest
@testable import DSHKit

final class HostGroupingTests: XCTestCase {
    // K1：同机器名、不同 instanceId → 不合并（Issue #1 的核心回归）
    func testDifferentInstancesOnSameMachineAreNotMerged() {
        let groups = HostMerge.duplicateGroups(keys: ["i-1", "i-2"])
        XCTAssertTrue(groups.isEmpty)
    }

    // K2：同 instanceId、机器名不同（改名/换网络）→ 合并
    func testSameInstanceWithDifferentMachineNamesIsMerged() {
        let groups = HostMerge.duplicateGroups(keys: ["i-1", "i-1"])
        XCTAssertEqual(groups, [[0, 1]])
    }

    // K3：全 nil → 不合并（宁可多一台，不能把不同机器并掉）
    func testNilKeysAreNeverMerged() {
        XCTAssertTrue(HostMerge.duplicateGroups(keys: [nil, nil]).isEmpty)
    }

    // K4：混合——有 key 的按 key 分，nil 不参与
    func testMixedKeysOnlyMergeEqualNonNil() {
        let groups = HostMerge.duplicateGroups(keys: ["i-1", nil, "i-1", nil])
        XCTAssertEqual(groups, [[0, 2]])
    }
}
