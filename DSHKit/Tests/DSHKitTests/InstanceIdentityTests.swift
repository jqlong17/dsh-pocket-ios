import XCTest
@testable import DSHKit

final class InstanceIdentityTests: XCTestCase {
    // K5：响应头规范化
    func testBlankHeaderIsNil() {
        XCTAssertNil(InstanceIdentity.normalize(header: "   "))
        XCTAssertNil(InstanceIdentity.normalize(header: ""))
        XCTAssertNil(InstanceIdentity.normalize(header: nil))
    }

    func testTrimsAndCapsLength() {
        XCTAssertEqual(InstanceIdentity.normalize(header: " abc-123 "), "abc-123")
        let long = String(repeating: "x", count: 200)
        XCTAssertEqual(InstanceIdentity.normalize(header: long)?.count, 64)
    }

    // K4：归组键优先 instanceId，其次机器名
    func testGroupingKeyPrefersInstanceId() {
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: "i-1", machineName: "mac"), "i-1")
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: nil, machineName: "mac"), "mac")
        XCTAssertNil(InstanceIdentity.groupingKey(instanceId: nil, machineName: nil))
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: "  ", machineName: "mac"), "mac")
    }
}
