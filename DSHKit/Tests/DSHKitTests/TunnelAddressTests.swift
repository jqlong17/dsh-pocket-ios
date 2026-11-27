import XCTest
@testable import DSHKit

final class TunnelAddressTests: XCTestCase {
    // K6：命名隧道地址固定；quick 模式没有固定地址
    func testNamedTunnelAddress() {
        XCTAssertEqual(TunnelAddress.fixedHostname(mode: "named", hostname: "dsh.example.com"),
                       "https://dsh.example.com")
        XCTAssertNil(TunnelAddress.fixedHostname(mode: "quick", hostname: "dsh.example.com"))
        XCTAssertNil(TunnelAddress.fixedHostname(mode: "named", hostname: "   "))
        XCTAssertNil(TunnelAddress.fixedHostname(mode: "named", hostname: nil))
    }

    func testNamedHostnameRejectsSchemeAndPath() {
        XCTAssertNil(TunnelAddress.normalizedHostname("https://dsh.example.com"))
        XCTAssertNil(TunnelAddress.normalizedHostname("dsh.example.com/path"))
        XCTAssertEqual(TunnelAddress.normalizedHostname(" dsh.example.com "), "dsh.example.com")
    }
}
