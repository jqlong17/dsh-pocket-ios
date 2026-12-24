import XCTest
@testable import DSHKit

final class RelayContentURLTests: XCTestCase {
    func testContentURLMapsToCanonicalAddress() {
        let url = URL(string: "dsh-relay://relay.pobbot.com/AbCdEf1234567890_xyz/api/file?path=%2Ftmp%2Fa.md")!
        XCTAssertEqual(DSHRelayURL.canonicalAddress(fromContentURL: url),
                       "dsh-relay://relay.pobbot.com/AbCdEf1234567890_xyz")
    }

    func testCanonicalAddressItself() {
        let url = URL(string: "dsh-relay://relay.pobbot.com/AbCdEf1234567890_xyz")!
        XCTAssertEqual(DSHRelayURL.canonicalAddress(fromContentURL: url),
                       "dsh-relay://relay.pobbot.com/AbCdEf1234567890_xyz")
    }

    func testHTTPURLIsNotRelay() {
        XCTAssertNil(DSHRelayURL.canonicalAddress(fromContentURL: URL(string: "http://10.0.0.1:3091/api/file")!))
    }

    func testBadRoomIsRejected() {
        XCTAssertNil(DSHRelayURL.canonicalAddress(fromContentURL: URL(string: "dsh-relay://host/short/api/file")!))
    }
}
