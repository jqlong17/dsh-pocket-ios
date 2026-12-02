import XCTest
@testable import DSHKit

final class ConnectFailurePolicyTests: XCTestCase {
    func testRouteClassifiesLanAddresses() {
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://192.168.1.20:3091"), .lan)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://10.56.167.232:3091"), .lan)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://172.20.1.5:3091"), .lan)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://mac.local:3091"), .lan)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://localhost:3091"), .lan)
    }

    func testRouteClassifiesTailscaleAddresses() {
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "https://ruskamacbook-pro.tail619842.ts.net"), .tailscale)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "https://dsh-server.tail619842.ts.net:8443"), .tailscale)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "http://100.122.177.95:3091"), .tailscale)
    }

    func testRouteClassifiesCloudflareAndCustomDomains() {
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "https://random-words.trycloudflare.com"), .cloudflare)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "https://dsh.example.com"), .otherPublic)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: nil), .unknown)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: "   "), .unknown)
    }

    /// 核心断言：局域网 502 不是「地址失效」，不能让用户去重新扫码。
    func testLan502IsNotStaleAddress() {
        XCTAssertFalse(DSHConnectFailurePolicy.isAddressStale(status: 502, address: "http://192.168.1.20:3091"))
        XCTAssertFalse(DSHConnectFailurePolicy.isAddressStale(status: 504, address: "http://10.56.167.232:3091"))
    }

    func testTailscale502IsNotStaleAddress() {
        XCTAssertFalse(DSHConnectFailurePolicy.isAddressStale(
            status: 502,
            address: "https://ruskamacbook-pro.tail619842.ts.net"
        ))
    }

    /// Cloudflare quick tunnel 是唯一「地址会自己变」的通道，保留原判据。
    func testCloudflare502IsStaleAddress() {
        XCTAssertTrue(DSHConnectFailurePolicy.isAddressStale(
            status: 502,
            address: "https://random-words.trycloudflare.com"
        ))
        XCTAssertTrue(DSHConnectFailurePolicy.isAddressStale(
            status: 530,
            address: "https://random-words.trycloudflare.com"
        ))
    }

    func testNon5xxStatusIsNeverStaleAddress() {
        XCTAssertFalse(DSHConnectFailurePolicy.isAddressStale(status: 401, address: "https://x.trycloudflare.com"))
        XCTAssertFalse(DSHConnectFailurePolicy.isAddressStale(status: 200, address: "https://x.trycloudflare.com"))
        XCTAssertFalse(DSHConnectFailurePolicy.isTunnelDownStatus(404))
    }
}
