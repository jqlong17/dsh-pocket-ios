import XCTest
@testable import DSHKit

final class HostRegistryPolicyTests: XCTestCase {
    func testIsAcpServiceMatchesKindInstanceOrMachine() {
        XCTAssertTrue(HostRegistryPolicy.isAcpService(serviceKind: "acp", instanceId: nil, machine: nil))
        XCTAssertTrue(HostRegistryPolicy.isAcpService(serviceKind: "dsh", instanceId: "agy-acp-123", machine: nil))
        XCTAssertTrue(HostRegistryPolicy.isAcpService(serviceKind: nil, instanceId: nil, machine: "Mac-Antigravity"))
        XCTAssertFalse(HostRegistryPolicy.isAcpService(serviceKind: "dsh", instanceId: "dsh-1", machine: "MacBook-Pro"))
    }

    func testDefaultPlaceholderNameDetection() {
        XCTAssertTrue(HostRegistryPolicy.isDefaultPlaceholderName("DSH 1"))
        XCTAssertTrue(HostRegistryPolicy.isDefaultPlaceholderName("DSH 12"))
        XCTAssertFalse(HostRegistryPolicy.isDefaultPlaceholderName("DSH 1 Mac"))
        XCTAssertFalse(HostRegistryPolicy.isDefaultPlaceholderName("反重力 1"))
    }

    func testResolveInitialHostIdPriorityOrder() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(id: "h1", isAcp: false, endpoints: ["https://a.ts.net"]),
            HostRegistryPolicy.HostDescriptor(id: "h2", isAcp: true, endpoints: ["https://b.ts.net:8444"])
        ]
        XCTAssertEqual(
            HostRegistryPolicy.resolveInitialHostId(hosts: hosts, persistedId: "h2", currentAddress: "https://a.ts.net"),
            "h2"
        )
        XCTAssertEqual(
            HostRegistryPolicy.resolveInitialHostId(hosts: hosts, persistedId: "missing", currentAddress: "https://b.ts.net:8444"),
            "h2"
        )
        XCTAssertEqual(
            HostRegistryPolicy.resolveInitialHostId(hosts: hosts, persistedId: nil, currentAddress: "https://other.ts.net"),
            "h1"
        )
        XCTAssertNil(
            HostRegistryPolicy.resolveInitialHostId(hosts: [], persistedId: "h1", currentAddress: "https://a.ts.net")
        )
    }

    func testFreePrimaryHostSkipsAcpHosts() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(id: "acp-1", isAcp: true, endpoints: ["https://acp.ts.net"]),
            HostRegistryPolicy.HostDescriptor(id: "dsh-1", isAcp: false, endpoints: ["https://dsh.ts.net"]),
            HostRegistryPolicy.HostDescriptor(id: "dsh-2", isAcp: false, endpoints: ["https://dsh2.ts.net"])
        ]
        XCTAssertEqual(HostRegistryPolicy.freePrimaryHostId(in: hosts), "dsh-1")
    }
}
