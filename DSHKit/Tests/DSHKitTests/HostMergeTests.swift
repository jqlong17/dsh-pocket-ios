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

    func testDescriptorMergeMergesSameInstanceIdAcrossRelayAndTailscale() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "relay-host",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/roomA123456789012"],
                instanceId: "iid-mac",
                machineName: "ruskadeMacBook-Pro.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "ts-host",
                isAcp: false,
                endpoints: ["https://mac.tail.ts.net"],
                instanceId: "iid-mac",
                machineName: "ruskadeMacBook-Pro.local"
            ),
        ]
        XCTAssertEqual(HostMerge.duplicateGroups(hosts: hosts), [[0, 1]])
    }

    func testDescriptorMergeMergesLegacyNilInstanceIdWithSingleKnownInstanceOnSameMachine() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "legacy-relay",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/roomA123456789012"],
                instanceId: nil,
                machineName: "ruskadeMacBook-Pro.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "ts-host",
                isAcp: false,
                endpoints: ["https://mac.tail.ts.net"],
                instanceId: "iid-mac",
                machineName: "ruskadeMacBook-Pro.local"
            ),
        ]
        XCTAssertEqual(HostMerge.duplicateGroups(hosts: hosts), [[0, 1]])
    }

    func testDescriptorMergeKeepsDistinctInstancesAndAcpSeparate() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "dsh-1",
                isAcp: false,
                endpoints: ["http://192.168.1.10:3091"],
                instanceId: "iid-1",
                machineName: "Mac.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "dsh-2",
                isAcp: false,
                endpoints: ["http://192.168.1.10:3092"],
                instanceId: "iid-2",
                machineName: "Mac.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "legacy-ambiguous",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/roomX123456789012"],
                instanceId: nil,
                machineName: "Mac.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "acp-1",
                isAcp: true,
                endpoints: ["https://mac.tail.ts.net:8444"],
                instanceId: nil,
                machineName: "Mac.local"
            ),
        ]
        XCTAssertTrue(HostMerge.duplicateGroups(hosts: hosts).isEmpty)
    }
}
