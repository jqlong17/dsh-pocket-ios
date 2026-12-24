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

    func testRelayToTailscaleSameInstanceMergesWithoutMultiHostPaywall() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-1",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: "inst-mac-1",
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        let matched = HostRegistryPolicy.matchingHostId(
            in: hosts,
            targetAddress: "https://ruska.tail123.ts.net",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        )
        XCTAssertEqual(matched, "mac-1")
        XCTAssertFalse(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "https://ruska.tail123.ts.net",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        ))
    }

    func testTailscaleToRelaySameInstanceMergesWithoutMultiHostPaywall() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-1",
                isAcp: false,
                endpoints: ["https://ruska.tail123.ts.net"],
                instanceId: "inst-mac-1",
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        let matched = HostRegistryPolicy.matchingHostId(
            in: hosts,
            targetAddress: "dsh-relay://relay.pobbot.com/RoomAbCdEf12345678",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        )
        XCTAssertEqual(matched, "mac-1")
        XCTAssertFalse(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "dsh-relay://relay.pobbot.com/RoomAbCdEf12345678",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        ))
    }

    func testLegacyRelayHostWithoutInstanceIdMergesWithTailscaleByMachineName() {
        // 存量旧版用户：Relay 主机已保存，但 instanceId == nil，机器名来自 Relay 配对配置
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "legacy-relay",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: nil,
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        let matched = HostRegistryPolicy.matchingHostId(
            in: hosts,
            targetAddress: "https://ruska.tail123.ts.net",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        )
        XCTAssertEqual(matched, "legacy-relay")
        XCTAssertFalse(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "legacy-relay",
            targetAddress: "https://ruska.tail123.ts.net",
            targetInstanceId: "inst-mac-1",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        ))
    }

    func testDifferentInstanceIdTriggersMultiHostPaywallEvenOnSameMachine() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-1",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: "inst-mac-1",
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        // 真正跨机（另一台电脑）
        XCTAssertTrue(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "https://office.tail123.ts.net",
            targetInstanceId: "inst-office-2",
            targetMachineName: "office-mac.local",
            targetIsAcp: false
        ))
        // 同机第 2 个独立 DSH 实例（不同 instanceId）
        XCTAssertTrue(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "http://192.168.1.20:3092",
            targetInstanceId: "inst-mac-2",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: false
        ))
    }

    func testLegacyDshHostNeverMergesWithAcpOnSameMachine() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "legacy-relay",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: nil,
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        XCTAssertNil(HostRegistryPolicy.matchingHostId(
            in: hosts,
            targetAddress: "https://ruska.tail123.ts.net:8444",
            targetInstanceId: "agy-acp-ruska",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: true
        ))
        XCTAssertTrue(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "legacy-relay",
            targetAddress: "https://ruska.tail123.ts.net:8444",
            targetInstanceId: "agy-acp-ruska",
            targetMachineName: "ruskadeMacBook-Pro.local",
            targetIsAcp: true
        ))
    }

    func testTwoSavedHostsAllowsPrimaryRerouteButBlocksSecondary() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-primary",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomPrimary123456"],
                instanceId: "inst-1",
                machineName: "Mac1.local"
            ),
            HostRegistryPolicy.HostDescriptor(
                id: "mac-secondary",
                isAcp: false,
                endpoints: ["https://mac2.ts.net"],
                instanceId: "inst-2",
                machineName: "Mac2.local"
            )
        ]
        XCTAssertFalse(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-primary",
            targetAddress: "https://mac1.ts.net",
            targetInstanceId: "inst-1",
            targetMachineName: "Mac1.local",
            targetIsAcp: false
        ))
        XCTAssertTrue(HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hosts,
            primaryHostId: "mac-primary",
            targetAddress: "dsh-relay://relay.pobbot.com/RoomSecond1234567",
            targetInstanceId: "inst-2",
            targetMachineName: "Mac2.local",
            targetIsAcp: false
        ))
    }

    func testUnreachableNetworkNeverTriggersProPaywall() {
        // 真实复现场景：已保存 1 台 Relay 主机，手机 Tailscale 关闭时扫 Tailscale 二维码
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-1",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: "inst-mac-1",
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        let decision = HostRegistryPolicy.evaluateProGate(
            probe: .unreachable(description: "URLError(-1003): cannotFindHost"),
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "https://ruskamacbook-pro.tail619842.ts.net",
            isPro: false,
            isDemoMode: false
        )
        XCTAssertEqual(decision, .abortNetworkError)

        // 502 网关断连同样不弹付费墙
        let gatewayDecision = HostRegistryPolicy.evaluateProGate(
            probe: DSHServiceIdentityProbe.fromHTTPResponse(statusCode: 502, data: Data(), headers: [:]),
            hosts: hosts,
            primaryHostId: "mac-1",
            targetAddress: "https://ruskamacbook-pro.tail619842.ts.net",
            isPro: false,
            isDemoMode: false
        )
        XCTAssertEqual(gatewayDecision, .abortNetworkError)
    }

    func testReachableOldPluginWithoutWhoamiStillEnforcesMultiHostOrMergesByHeader() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(
                id: "mac-1",
                isAcp: false,
                endpoints: ["dsh-relay://relay.pobbot.com/RoomAbCdEf12345678"],
                instanceId: "inst-mac-1",
                machineName: "ruskadeMacBook-Pro.local"
            )
        ]
        // 真正第 2 台老插件主机（404 无 whoami 且无任何头）：可达，仍拦 .multiHost，不能绕过 Pro 门禁
        let secondOldHost = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 404,
            data: Data(),
            headers: [:]
        )
        XCTAssertEqual(
            HostRegistryPolicy.evaluateProGate(
                probe: secondOldHost,
                hosts: hosts,
                primaryHostId: "mac-1",
                targetAddress: "http://192.168.1.99:3091",
                isPro: false,
                isDemoMode: false
            ),
            .requireMultiHost
        )

        // 同机老插件（404 但响应头携带 x-dsh-machine/x-dsh-instance）：仍正确归并放行
        let sameOldHost = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 404,
            data: Data(),
            headers: ["x-dsh-machine": "ruskadeMacBook-Pro.local", "x-dsh-instance": "inst-mac-1"]
        )
        XCTAssertEqual(
            HostRegistryPolicy.evaluateProGate(
                probe: sameOldHost,
                hosts: hosts,
                primaryHostId: "mac-1",
                targetAddress: "http://192.168.1.20:3091",
                isPro: false,
                isDemoMode: false
            ),
            .allow
        )
    }

    func testResolveFreePrimaryHostIdSkipsConnectedAcpHost() {
        let hosts = [
            HostRegistryPolicy.HostDescriptor(id: "acp-1", isAcp: true, endpoints: ["https://mac.ts.net:8444"]),
            HostRegistryPolicy.HostDescriptor(id: "dsh-1", isAcp: false, endpoints: ["https://mac.ts.net"]),
            HostRegistryPolicy.HostDescriptor(id: "dsh-2", isAcp: false, endpoints: ["https://other.ts.net"])
        ]
        // 当前连着 ACP 主机时，免费主主机必须跳过 ACP，落到第一台非 ACP 主机
        XCTAssertEqual(
            HostRegistryPolicy.resolveFreePrimaryHostId(connectedHostId: "acp-1", connectedHostIsAcp: true, hosts: hosts),
            "dsh-1"
        )
        // 当前连着非 ACP 主机时，优先当前主机
        XCTAssertEqual(
            HostRegistryPolicy.resolveFreePrimaryHostId(connectedHostId: "dsh-2", connectedHostIsAcp: false, hosts: hosts),
            "dsh-2"
        )
    }

    func testVaultKeyPolicyIsolatesSameHostDshAndAcpPortsWhilePreservingLegacyLookup() {
        // 默认端口省略，非默认端口（如 ACP :8444）必须独立成键
        XCTAssertEqual(DSHVaultKeyPolicy.instanceMapKey(for: "https://mac.ts.net"), "mac.ts.net")
        XCTAssertEqual(DSHVaultKeyPolicy.instanceMapKey(for: "https://mac.ts.net:443"), "mac.ts.net")
        XCTAssertEqual(DSHVaultKeyPolicy.instanceMapKey(for: "https://mac.ts.net:8444"), "mac.ts.net:8444")
        XCTAssertEqual(DSHVaultKeyPolicy.instanceMapKey(for: "http://192.168.1.10:3096"), "192.168.1.10:3096")
        XCTAssertEqual(
            DSHVaultKeyPolicy.instanceMapKey(for: "dsh-relay://relay.pobbot.com/RoomA12345678901"),
            "relay.relay.pobbot.com.RoomA12345678901"
        )

        // 同域名并存 DSH(:443) 与 ACP(:8444) 互不覆盖，且 ACP 绝不误迁 DSH 的旧裸 host 槽凭证
        var map: [String: String] = [:]
        let dshWrite = DSHVaultKeyPolicy.recordInstanceId("inst-dsh", for: "https://mac.ts.net", in: map)
        map = dshWrite.updated
        XCTAssertTrue(dshWrite.shouldMigrateLegacyHostSlot)

        let acpWrite = DSHVaultKeyPolicy.recordInstanceId("agy-acp-mac", for: "https://mac.ts.net:8444", in: map)
        map = acpWrite.updated
        XCTAssertFalse(acpWrite.shouldMigrateLegacyHostSlot)

        XCTAssertEqual(DSHVaultKeyPolicy.lookupInstanceId(for: "https://mac.ts.net", in: map), "inst-dsh")
        XCTAssertEqual(DSHVaultKeyPolicy.lookupInstanceId(for: "https://mac.ts.net:443", in: map), "inst-dsh")
        XCTAssertEqual(DSHVaultKeyPolicy.lookupInstanceId(for: "https://mac.ts.net:8444", in: map), "agy-acp-mac")

        // 尚未写入 :8444 时，HTTPS 非默认端口也不会误读 :443 的 DSH instanceId
        XCTAssertNil(DSHVaultKeyPolicy.lookupInstanceId(for: "https://mac.ts.net:8444", in: ["mac.ts.net": "inst-dsh"]))

        // 兼容老版单服务 LAN 裸 IP 映射
        XCTAssertEqual(
            DSHVaultKeyPolicy.lookupInstanceId(for: "http://192.168.1.10:3096", in: ["192.168.1.10": "inst-lan"]),
            "inst-lan"
        )
    }
}
