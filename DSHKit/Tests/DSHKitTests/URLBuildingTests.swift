import XCTest
@testable import DSHKit

final class URLBuildingTests: XCTestCase {
    // P01
    func testWebSocketURLAddsLeadingSlash() throws {
        let base = try XCTUnwrap(DSHURL.normalizedBase("http://192.168.1.10:3081"))
        let url = try XCTUnwrap(DSHURL.webSocketURL(from: base, path: "api/remote.mux"))
        XCTAssertEqual(url.absoluteString, "ws://192.168.1.10:3081/api/remote.mux")
    }

    // P01 变体：https → wss
    func testWebSocketURLUsesWSSForHTTPS() throws {
        let base = try XCTUnwrap(DSHURL.normalizedBase("https://example.trycloudflare.com"))
        let url = try XCTUnwrap(DSHURL.webSocketURL(from: base, path: "api/remote.mux"))
        XCTAssertEqual(url.absoluteString, "wss://example.trycloudflare.com/api/remote.mux")
    }

    // P02
    func testNormalizeBaseAddsScheme() throws {
        let url = try XCTUnwrap(DSHURL.normalizedBase("192.168.1.10:3081"))
        XCTAssertEqual(url.absoluteString, "http://192.168.1.10:3081")
    }

    // P02 变体：零宽字符/空白
    func testNormalizeBaseStripsZeroWidthAndWhitespace() throws {
        let raw = "  \u{200B}192.168.1.10:3081\u{200D}  "
        let url = try XCTUnwrap(DSHURL.normalizedBase(raw))
        XCTAssertEqual(url.absoluteString, "http://192.168.1.10:3081")
    }

    func testNormalizeBaseMapsWebSocketSchemesAndCase() throws {
        XCTAssertEqual(
            try XCTUnwrap(DSHURL.normalizedBase("ws://192.168.1.10:3081")).absoluteString,
            "http://192.168.1.10:3081"
        )
        XCTAssertEqual(
            try XCTUnwrap(DSHURL.normalizedBase("wss://my-mac.ts.net:8444")).absoluteString,
            "https://my-mac.ts.net:8444"
        )
        XCTAssertEqual(
            try XCTUnwrap(DSHURL.normalizedBase("  WS://192.168.1.10:3081  ")).absoluteString,
            "http://192.168.1.10:3081"
        )
        XCTAssertEqual(
            try XCTUnwrap(DSHURL.normalizedBase("HTTPS://host.example:8444")).absoluteString,
            "https://host.example:8444"
        )
    }

    func testNormalizeBaseRejectsEmptyAndInvalid() {
        XCTAssertNil(DSHURL.normalizedBase("   "))
        XCTAssertNil(DSHURL.normalizedBase("http://"))
        XCTAssertNil(DSHURL.normalizedBase("ws://"))
        XCTAssertNil(DSHURL.normalizedBase("ftp://192.168.1.10:21"))
    }

    func testNormalizedStoredAddressCleansLegacyAndRejectsGarbage() {
        XCTAssertEqual(DSHURL.normalizedStoredAddress("  192.168.1.10:3081/  "), "http://192.168.1.10:3081")
        XCTAssertEqual(DSHURL.normalizedStoredAddress("wss://host.ts.net:8444/?token=SECRET"), "https://host.ts.net:8444")
        XCTAssertEqual(
            DSHURL.normalizedStoredAddress("  dsh-relay://relay.pobbot.com/_ieNNO1Y6sKUlPbXl6CKOYg_  "),
            "dsh-relay://relay.pobbot.com/_ieNNO1Y6sKUlPbXl6CKOYg_"
        )
        XCTAssertEqual(
            DSHURL.normalizedBase("dsh-relay://relay.pobbot.com/_ieNNO1Y6sKUlPbXl6CKOYg_")?.absoluteString,
            "dsh-relay://relay.pobbot.com/_ieNNO1Y6sKUlPbXl6CKOYg_"
        )
        XCTAssertNil(DSHURL.normalizedStoredAddress(nil))
        XCTAssertNil(DSHURL.normalizedStoredAddress(""))
        XCTAssertNil(DSHURL.normalizedStoredAddress("   "))
        XCTAssertNil(DSHURL.normalizedStoredAddress("http://"))
        XCTAssertNil(DSHURL.normalizedStoredAddress("ftp://example.com"))
    }
}
